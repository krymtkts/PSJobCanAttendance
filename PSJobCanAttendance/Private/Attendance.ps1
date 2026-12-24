function Get-AttendanceRowDate {
    [OutputType([datetime])]
    param([Parameter(Mandatory)][AllowEmptyString()][string] $Cell)

    # NOTE: Inspect href in place to avoid a function call for every menu link.
    $date = $null
    foreach ($tag in $script:HtmlTag.Matches($Cell)) {
        $url = $null
        foreach ($attribute in $script:HtmlAttribute.Matches($tag.Value)) {
            if ($attribute.Groups[1].Value -eq 'href') {
                $url = [Net.WebUtility]::HtmlDecode($attribute.Groups['value'].Value)
                break
            }
        }
        if (!$url) {
            continue
        }
        $parts = @{}
        foreach ($pair in [regex]::Matches($url, '[?&](year|month|day)=(\d+)(?=[&#]|$)')) {
            $parts[$pair.Groups[1].Value] = [int]$pair.Groups[2].Value
        }
        if ($parts.Count -ne 3) {
            continue
        }
        try {
            $candidate = [datetime]::new($parts.year, $parts.month, $parts.day)
        }
        catch {
            throw 'Invalid attendance date.'
        }
        if ($date -and $date -ne $candidate) {
            throw 'Ambiguous attendance date.'
        }
        $date = $candidate
    }
    if (!$date) {
        throw 'Missing attendance date.'
    }
    $label = [Net.WebUtility]::HtmlDecode(($Cell -replace $script:HtmlTag, '')).Trim()
    if ($label -match '^(\d{1,2})/(\d{1,2})(?!\d)' -and
        ($date.Month -ne [int]$Matches[1] -or $date.Day -ne [int]$Matches[2])) {
        throw 'Inconsistent attendance date.'
    }
    return $date
}

function Get-AttendanceTable {
    # Returns List[AttendanceSheetRow]. Use IList here because PowerShell can resolve
    # the generic type in OutputType using a previous module copy's row type.
    [OutputType([Collections.IList])]
    param([Parameter(Mandatory)][string] $Content)

    # NOTE: Match whole tags before dropping decoration. Retain links for the date reader.
    $html = $Content -replace $script:SheetFilter, '${keep}'
    $stack = [Collections.Generic.Stack[string]]::new()
    $footer = $false
    foreach ($token in $script:HtmlTag.Matches($html)) {
        $name = $token.Groups['tag'].Value
        if ($name -eq 'a' -or !$name) {
            continue
        }
        if (!$token.Groups['end'].Length) {
            switch ($name) {
                'table' {
                    if ($stack.Count) {
                        throw 'Nested attendance table.'
                    }
                    $table = $script:AttendanceSheetRowListType::new()
                }
                'tfoot' {
                    if (!$stack.Count -or $stack.Peek() -ne 'table') {
                        throw 'Invalid attendance footer.'
                    }
                    $footer = $true
                }
                'tr' {
                    if (!$stack.Count -or $stack.Peek() -notin 'table', 'tfoot') {
                        throw 'Invalid attendance row.'
                    }
                    $row = [AttendanceSheetRow]::new()
                }
                default {
                    if (!$stack.Count -or $stack.Peek() -ne 'tr') {
                        throw 'Invalid attendance cell.'
                    }
                    $offset = $token.Index + $token.Length
                }
            }
            $stack.Push($name)
            continue
        }
        if (!$stack.Count -or $stack.Pop() -ne $name) {
            throw 'Mismatched attendance tags.'
        }

        if ($footer -and $name -ne 'tfoot') {
            continue
        }
        switch ($name) {
            'tfoot' { $footer = $false }
            'table' { , $table }
            'tr' { $table.Add($row) }
            default {
                if ($name -eq 'th') {
                    $row.HasHeading = $true
                }
                # NOTE: Only th may supply a column name. Keep positions for non-heading cells.
                if (!$table.Count -and $name -ne 'th') {
                    $row.Cells.Add('')
                }
                else {
                    $row.Cells.Add($html.Substring($offset, $token.Index - $offset))
                }
            }
        }
    }
    if ($stack.Count) {
        throw 'Incomplete attendance table.'
    }
}

function Read-AttendanceTable {
    [OutputType([Collections.Generic.List[hashtable]])]
    param(
        [Parameter(Mandatory)][string] $Content,
        [Parameter(Mandatory)][string[]] $Headers
    )

    $found = $false
    $rows = [Collections.Generic.List[hashtable]]::new()
    foreach ($table in @(Get-AttendanceTable $Content)) {
        if (!$table.Count) {
            continue
        }
        $columns = @{}
        $duplicate = $false
        $index = 0
        foreach ($raw in $table[0].Cells) {
            $label = [Net.WebUtility]::HtmlDecode(($raw -replace $script:HtmlTag, '')) -replace '\s', ''
            if ($label -in $Headers) {
                if ($columns.ContainsKey($label)) {
                    $duplicate = $true
                }
                $columns[$label] = $index
            }
            $index++
        }
        if ($columns.Count -ne $Headers.Count) {
            continue
        }
        if ($found -or $duplicate) {
            throw 'Ambiguous attendance table.'
        }
        $found = $true
        for ($i = 1; $i -lt $table.Count; $i++) {
            $row = $table[$i]
            if ($row.HasHeading -or $row.Cells.Count -ne $index) {
                throw 'Invalid attendance row.'
            }
            $values = @{}
            foreach ($key in $Headers) {
                $values[$key] = $row.Cells[$columns[$key]]
            }
            $rows.Add($values)
        }
    }
    if (!$rows.Count) {
        throw 'Missing attendance rows.'
    }
    return , $rows
}

function Find-AttendanceRecord {
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([Parameter(Mandatory)][string] $Content)

    $rows = Read-AttendanceTable -Content $Content -Headers '日付', '出勤時刻', '退勤時刻', '勤怠状況'
    $records = @{}
    $timePattern = '^(?:(?:[0-3][0-9]|4[0-7]):[0-5][0-9])?$'
    foreach ($row in $rows) {
        $record = [AttendanceRecord]::new()
        $record.Date = Get-AttendanceRowDate $row['日付']
        if ($records.ContainsKey($record.Date)) {
            throw 'Duplicate attendance date.'
        }
        $record.Start = [Net.WebUtility]::HtmlDecode(($row['出勤時刻'] -replace $script:HtmlTag, '')).Trim()
        $record.End = [Net.WebUtility]::HtmlDecode(($row['退勤時刻'] -replace $script:HtmlTag, '')).Trim()
        $record.Status = [Net.WebUtility]::HtmlDecode(($row['勤怠状況'] -replace $script:HtmlTag, '')).Trim()
        if ($record.End -eq '(勤務中)' -and $record.Start) {
            $record.End = ''
        }
        if ($record.Start -notmatch $timePattern -or $record.End -notmatch $timePattern) {
            throw 'Invalid attendance time.'
        }
        $records[$record.Date] = $record
    }
    return $records
}

function Get-AttendanceRecord {
    [CmdletBinding()]
    param (
        [Parameter(
            Position = 0,
            ValueFromPipeline
        )]
        [ValidateNotNullOrEmpty()]
        [DateTime]
        $Date = (Get-Date),
        [switch] $AllowReauthentication,
        [switch] $Quiet
    )

    process {
        $Year, $Month = $Date.Year, $Date.Month.ToString('00')
        $MyPage = "https://ssl.jobcan.jp/employee/attendance?year=$Year&month=$Month"
        $content = Get-AttendancePage -Uri $MyPage -AllowReauthentication:$AllowReauthentication -Quiet:$Quiet
        $AllowReauthentication = $false
        try {
            $Records = Find-AttendanceRecord -Content $content
            Write-JobCanMessage "Succeed to get content. $(Get-DateForDisplay)" -Quiet:$Quiet
            return $Records
        }
        catch {
            Write-Error 'Failed to get time record.'
            throw
        }
    }
}

function Get-PunchHistoryRow {
    [OutputType([PunchHistoryRow])]
    param(
        [Parameter(Mandatory)]
        [string] $Content,
        [switch] $IncludeActions
    )

    $region = Find-HtmlRegion -Content $Content -Tag div -Id 'logs-table' -RequireUnique
    # Only the explicit empty state means there are no punches.
    $inner = ($region.Inner -replace '(?s)<!--.*?-->', '').Trim()
    if ($inner -match '(?is)^(<div\b[^>]*>)\s*打刻一覧\s*</div>$' -and
        (Get-HtmlAttribute -Tag $Matches[1] -Name class) -match '(?:^|\s)jbc-text-muted(?:\s|$)') {
        return
    }
    if ($inner -notmatch '(?is)^(?<wrap><div\b[^>]*>\s*)?<table\b.*</table>(?(wrap)\s*</div>)$') {
        throw 'Cannot determine punch eligibility: invalid punch history.'
    }

    $markup = if ($IncludeActions) { '修正・削除・取下げ' }
    $rows = Read-HtmlTable -Region $region -MarkupColumn $markup -Headers '打刻区分', '時刻', '修正・削除・取下げ'
    $records = $script:PunchHistoryRowListType::new()
    foreach ($row in $rows) {
        $clock = $row['時刻']
        $record = [PunchHistoryRow]::new()
        $record.Event = $row['打刻区分'].Text
        $record.Time = $clock.Text
        $record.Status = $row['修正・削除・取下げ'].Text
        if ($IncludeActions) {
            $record.Actions = $row['修正・削除・取下げ'].Markup
        }
        $record.HasStrike = $clock.HasStrike
        $record.IsFullyStruck = $clock.IsFullyStruck
        $records.Add($record)
    }
    if ($IncludeActions) {
        Assert-UniquePunchForm -Actions $records.Actions
    }
    return $records
}

function Get-PunchHistory {
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [string] $Content,
        [Parameter(Mandatory)]
        [datetime] $Date,
        [switch] $IncludeActions
    )

    $fields = Get-AttendanceEditField -Content $Content -Names year, month, day
    if ($fields.year -cnotmatch '^[0-9]{4}$' -or $fields.month -cnotmatch '^[0-9]{1,2}$' -or
        $fields.day -cnotmatch '^[0-9]{1,2}$' -or $Date.Year -ne [int]$fields.year -or
        $Date.Month -ne [int]$fields.month -or $Date.Day -ne [int]$fields.day) {
        throw 'Cannot determine punch eligibility: unexpected history date.'
    }

    Get-PunchHistoryRow -Content $Content -IncludeActions:$IncludeActions | ForEach-Object {
        if ($_.Time -notmatch '^(?:[0-3][0-9]|4[0-7]):[0-5][0-9]$') {
            throw 'Cannot determine punch eligibility: invalid punch time.'
        }
        if ($_.IsDeleted()) {
            return
        }
        if ($_.Event -notin '出勤', '退勤', '休憩開始', '休憩終了' -or $_.HasStrike -or
            ($_.Status -replace '\s', '') -notmatch '^(?:承認済み|-)(?:通信中)?(?:修正)?(?:削除)?$') {
            throw 'Cannot determine punch eligibility: unknown or pending punch.'
        }
        if ($IncludeActions) {
            $_
        }
        else {
            [PSCustomObject]@{ Event = $_.Event; Time = $_.Time }
        }
    }
}

function Test-WorkPunch {
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('work_start', 'work_end')]
        [string] $TimeRecordEvent,
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [PSCustomObject[]] $History,
        [Parameter(Mandatory)]
        [string] $CurrentTime
    )

    $working = $false
    $lastTime = $null
    $History | Where-Object Event -In '出勤', '退勤' | ForEach-Object {
        $clockIn = $_.Event -eq '出勤'
        if ($_.Time -eq $lastTime -or $clockIn -eq $working) {
            throw 'Cannot determine punch eligibility: inconsistent work punches.'
        }
        $working = $clockIn
        $lastTime = $_.Time
    }
    if ($lastTime -gt $CurrentTime) {
        return $false
    }
    if ($TimeRecordEvent -eq 'work_start') {
        return -not $working
    }
    return $working
}

function Test-BreakPunch {
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('rest_start', 'rest_end')]
        [string] $TimeRecordEvent,
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [PSCustomObject[]] $History,
        [Parameter(Mandatory)]
        [string] $CurrentTime
    )

    $working = $false
    $onBreak = $false
    $lastTime = $null
    $History | ForEach-Object {
        if ($_.Time -eq $lastTime) {
            throw 'Cannot determine break eligibility: multiple punches in the same minute.'
        }
        $lastTime = $_.Time
        if ($_.Time -gt $CurrentTime) {
            return
        }

        switch ($_.Event) {
            '出勤' {
                if ($working) {
                    throw 'Cannot determine break eligibility: repeated clock-in.'
                }
                $working = $true
            }
            '退勤' {
                if (!$working -or $onBreak) {
                    throw 'Cannot determine break eligibility: unexpected clock-out.'
                }
                $working = $false
            }
            '休憩開始' {
                if (!$working -or $onBreak) {
                    throw 'Cannot determine break eligibility: unexpected break start.'
                }
                $onBreak = $true
            }
            '休憩終了' {
                if (!$onBreak) {
                    throw 'Cannot determine break eligibility: missing break start.'
                }
                $onBreak = $false
            }
        }
    }

    # Only a leading future end closes the current break. Later pairs are independent.
    $scheduled = @($History | Where-Object {
            $_.Time -gt $CurrentTime -and $_.Event -in '休憩開始', '休憩終了'
        })
    $previousEvent = $null
    $scheduled | ForEach-Object {
        if ($_.Event -eq $previousEvent) {
            throw 'Cannot determine break eligibility: repeated scheduled break punch.'
        }
        $previousEvent = $_.Event
    }
    $hasScheduledEnd = $scheduled.Count -gt 0 -and $scheduled[0].Event -eq '休憩終了'
    if ($hasScheduledEnd -and !$onBreak) {
        throw 'Cannot determine break eligibility: missing scheduled break start.'
    }
    if (!$working -or $hasScheduledEnd -or $CurrentTime -in $History.Time) {
        return $false
    }
    if ($TimeRecordEvent -eq 'rest_start') {
        return -not $onBreak
    }
    return $onBreak
}

function Test-CanRecord {
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [ValidateSet('work_start', 'work_end', 'rest_start', 'rest_end')]
        $TimeRecordEvent,
        [switch] $AllowReauthentication,
        [switch] $Quiet
    )
    process {
        $now = Get-Date
        $uri = 'https://ssl.jobcan.jp/employee/adit/modify/?year={0}&month={1}&day={2}' -f $now.Year, $now.Month, $now.Day
        $content = Get-AttendancePage -Uri $uri -AllowReauthentication:$AllowReauthentication -Quiet:$Quiet
        $params = @{
            TimeRecordEvent = $TimeRecordEvent
            History = @(Get-PunchHistory -Content $content -Date $now | Sort-Object Time)
            CurrentTime = $now.ToString('HH:mm', [cultureinfo]::InvariantCulture)
        }
        $allowed = if ($TimeRecordEvent -in 'work_start', 'work_end') {
            Test-WorkPunch @params
        }
        else {
            Test-BreakPunch @params
        }
        Write-JobCanMessage "Succeed to get content. $(Get-DateForDisplay)" -Quiet:$Quiet
        return $allowed
    }
}
