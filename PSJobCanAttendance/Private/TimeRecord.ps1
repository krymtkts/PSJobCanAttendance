function Test-AttendanceSubmission {
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [int] $StatusCode,
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $Content
    )

    # ConvertFrom-Json can unwrap a single-element array.
    if ($StatusCode -lt 200 -or $StatusCode -ge 300 -or $Content -notmatch '^\s*\{') {
        return $false
    }
    try {
        $data = ConvertFrom-Json -InputObject $Content -ErrorAction Stop
    }
    catch {
        return $false
    }
    if ($null -eq $data.PSObject.Properties['result']) {
        return $false
    }
    $result = $data.result
    return ($result -is [int] -or $result -is [long]) -and $result -eq 1
}

function Invoke-AttendanceSubmission {
    param(
        [Parameter(Mandatory)]
        [hashtable] $Request,
        [Parameter(Mandatory)]
        [string] $FailureMessage,
        [switch] $PassThru
    )

    try {
        $response = Invoke-WebRequest @Request -ErrorAction Stop -Verbose:$false
    }
    catch {
        throw [System.InvalidOperationException]::new($FailureMessage, $_.Exception)
    }
    Write-Verbose "Attendance POST HTTP $([int]$response.StatusCode)"
    if (!(Test-AttendanceSubmission -StatusCode $response.StatusCode -Content $response.Content)) {
        throw $FailureMessage
    }
    if ($PassThru) {
        return ConvertFrom-Json -InputObject $response.Content -ErrorAction Stop
    }
}

function Get-AttendanceGroupId {
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string] $Content,
        [switch] $Edit
    )

    try {
        $id = 'adit_group_id'
        if ($Edit) {
            $id = 'group_id_value'
            $Content = (Find-HtmlRegion -Content $Content -Tag form -Id modifyForm -RequireUnique).Inner
        }
        $select = Find-HtmlRegion -Content $Content -Tag select -Id $id -RequireUnique
    }
    catch {
        throw 'Cannot identify the attendance group selector. Specify -AditGroupId.'
    }

    $failure = 'Cannot determine a single attendance group. Specify -AditGroupId.'
    $opening = $select.Tokens[$select.First - 1].Value
    if ($Edit -and (Get-HtmlAttribute $opening name) -cne 'group_id') {
        throw $failure
    }
    $option = $null
    $script:HtmlTag.Matches($select.Inner) | ForEach-Object {
        $name = $_.Groups['tag'].Value
        if ($name -in 'select', 'optgroup') {
            throw $failure
        }
        if ($name -eq 'option' -and !$_.Groups['end'].Length) {
            if ($option) {
                throw $failure
            }
            $option = $_.Value
        }
    }
    if (!$option) {
        throw $failure
    }
    $opening, $option | ForEach-Object {
        if (($_ -replace $script:HtmlAttribute, ' ') -match '\sdisabled(?=[\s/>])' -or
            $null -ne (Get-HtmlAttribute $_ disabled)) {
            throw $failure
        }
    }
    $value = Get-HtmlAttribute $option value
    if ([string]::IsNullOrWhiteSpace($value)) {
        throw $failure
    }
    return $value
}

function Send-TimeRecord {
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [ValidateSet('work_start', 'work_end', 'rest_start', 'rest_end')]
        $TimeRecordEvent,
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]
        $AditGroupId,
        [Parameter()]
        [int]
        $NightShift = 0,
        [Parameter()]
        [string]
        $Notice = '',
        [switch] $Quiet
    )

    process {
        $MyPage = 'https://ssl.jobcan.jp/employee'
        $content = Get-AttendancePage -Uri $MyPage -Quiet:$Quiet
        $page = Get-HtmlForm -Content $content
        $fields = Get-HtmlFieldValue -Inputs $page.Inputs -Names token -Description 'punch token'
        $Token = $fields.token
        if (!$AditGroupId) {
            $AditGroupId = Get-AttendanceGroupId -Content $content
        }

        $TimeRecorder = 'https://ssl.jobcan.jp/employee/index/adit'

        $Body = @{
            'is_yakin' = $NightShift
            'adit_item' = $TimeRecordEvent
            'notice' = $Notice
            'token' = $Token
            'adit_group_id' = $AditGroupId
            '_' = '' # ?
        }
        $LoginParams = @{
            Method = 'Post'
            Uri = $TimeRecorder
            WebSession = $MySession
            Body = $Body
        }
        $failureMessage = "Could not confirm $TimeRecordEvent. Check your attendance before retrying."
        Invoke-AttendanceSubmission -Request $LoginParams -FailureMessage $failureMessage
        Write-JobCanMessage "Succeed to send time record. $TimeRecordEvent $(Get-DateForDisplay) AditGroupId=$($Body.adit_group_id)" -Quiet:$Quiet
    }
}

function ConvertTo-AttendanceEditDateTime {
    param (
        [Parameter(Mandatory)]
        [datetime]
        $RecordTime,
        [switch]
        $AfterMidnight
    )

    $workDate = $RecordTime.Date
    $hour = $RecordTime.Hour
    if ($AfterMidnight) {
        $workDate = $workDate.AddDays(-1)
        # NOTE: JobCan uses a 48-hour clock for workday records.
        # NOTE: Adding 24 hours keeps the same clock time on the previous workday (04:00 becomes 28:00).
        $hour += 24
    }
    [PSCustomObject]@{
        Year = $workDate.Year
        Month = $workDate.Month
        Day = $workDate.Day
        Time = ('{0:D2}{1:D2}' -f $hour, $RecordTime.Minute)
    }
}

function New-AttendanceEditRequestBody {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Only constructs a request body in memory.')]
    param (
        [Parameter(Mandatory)]
        [ValidateSet('work_start', 'work_end', 'rest_start', 'rest_end')]
        [string]
        $TimeRecordEvent,
        [Parameter(Mandatory)]
        [datetime]
        $RecordTime,
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]
        $Token,
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]
        $ClientId,
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]
        $EmployeeId,
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]
        $AditGroupId,
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]
        $Notice,
        [switch]
        $AfterMidnight
    )

    $recTime = ConvertTo-AttendanceEditDateTime -RecordTime $RecordTime -AfterMidnight:$AfterMidnight
    @{
        'token' = $Token
        'year' = $recTime.Year
        'month' = $recTime.Month
        'day' = $recTime.Day
        'client_id' = $ClientId
        'employee_id' = $EmployeeId
        'adit_item' = $TimeRecordEvent
        'delete_minutes' = ''
        'time' = $recTime.Time
        'group_id' = $AditGroupId
        'notice' = $Notice
        '_' = '' # ?
    }
}

function Get-AttendanceEditField {
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [string] $Content,
        [Parameter(Mandatory)]
        [string[]] $Names
    )

    try {
        $forms = @(Get-HtmlForm -Content $Content -Id modifyForm -CaseSensitive)
    }
    catch {
        throw 'Invalid attendance edit form.'
    }
    if ($forms.Count -ne 1) {
        throw 'Missing or ambiguous attendance edit form.'
    }
    $form = $forms[0]
    $action = Get-HtmlAttribute $form.Tag action
    if ((Get-HtmlAttribute $form.Tag method) -ne 'POST' -or
        !$action -or ($action -split '[?#]', 2)[0] -cnotmatch '/adit/insert/?$') {
        throw 'Unexpected attendance edit form target.'
    }
    Get-HtmlFieldValue -Inputs $form.Inputs -Names $Names -CaseSensitive -Description 'attendance edit field'
}

function Get-AttendanceEditForm {
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [string] $Content
    )

    $fields = Get-AttendanceEditField -Content $Content -Names token, client_id, employee_id
    return @{
        Token = $fields.token
        ClientId = $fields.client_id
        EmployeeId = $fields.employee_id
    }
}

function Edit-TimeRecord {
    [CmdletBinding()]
    param (
        [Parameter(Mandatory,
            ValueFromPipelineByPropertyName)]
        [ValidateSet('work_start', 'work_end', 'rest_start', 'rest_end')]
        $TimeRecordEvent,
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]
        $AditGroupId,
        [Parameter(Mandatory,
            Position = 0,
            ValueFromPipeline,
            ValueFromPipelineByPropertyName
        )]
        [DateTime]
        $RecordTime,
        [Parameter()]
        [string]
        $Notice = '',
        [Parameter(ValueFromPipelineByPropertyName)]
        [switch]
        $AfterMidnight,
        [switch] $AllowReauthentication,
        [switch] $Quiet
    )

    begin {
        $ModifyPage = 'https://ssl.jobcan.jp/employee/adit/modify/'
        $content = Get-AttendancePage -Uri $ModifyPage -AllowReauthentication:$AllowReauthentication -Quiet:$Quiet
        $fields = Get-AttendanceEditForm -Content $content
        if (!$AditGroupId) {
            $AditGroupId = Get-AttendanceGroupId -Content $content -Edit
        }
    }

    process {
        $TimeRecorder = 'https://ssl.jobcan.jp/employee/adit/insert'
        $BodyParams = @{
            TimeRecordEvent = $TimeRecordEvent
            RecordTime = $RecordTime
            AditGroupId = $AditGroupId
            Notice = $Notice
            AfterMidnight = $AfterMidnight
        }
        $Body = New-AttendanceEditRequestBody @BodyParams @fields
        $RecordParams = @{
            Method = 'Post'
            Uri = $TimeRecorder
            WebSession = $MySession
            Body = $Body
        }
        $failureMessage = "Could not confirm $TimeRecordEvent at $($RecordTime.ToString('yyyy-MM-dd HH:mm')). Check the edit history before retrying."
        Invoke-AttendanceSubmission -Request $RecordParams -FailureMessage $failureMessage
        Write-JobCanMessage "Succeed to send time record. $TimeRecordEvent $($Body.year)-$($Body.month)-$($Body.day) $($Body.time) AditGroupId=$($Body.group_id)" -Quiet:$Quiet
    }
}

function Send-JobCanBeginningRest {
    [CmdletBinding()]
    param (
        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]
        $AditGroupId,
        [switch] $Quiet
    )
    begin {
        Write-JobCanMessage 'try to begin rest.' -Quiet:$Quiet
    }

    process {
        Restore-JobCanAuthentication
        $allowReauthentication = $null -ne $script:MySession
        Connect-JobCanCloudAttendance -Quiet:$Quiet
        $Recordable = Test-CanRecord rest_start -AllowReauthentication:$allowReauthentication -Quiet:$Quiet
        if ($Recordable) {
            Send-TimeRecord -TimeRecordEvent rest_start -AditGroupId $AditGroupId -Quiet:$Quiet
        }
    }

    end {
        if ($Recordable) {
            Write-JobCanMessage 'began rest!! 😪' -Quiet:$Quiet
        }
        else {
            Write-JobCanMessage 'Cannot record. A break cannot start now. 😅' -Quiet:$Quiet
        }
    }
}

function Send-JobCanFinishingRest {
    [CmdletBinding()]
    param (
        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]
        $AditGroupId,
        [switch] $Quiet
    )
    begin {
        Write-JobCanMessage 'try to finish rest.' -Quiet:$Quiet
    }

    process {
        Restore-JobCanAuthentication
        $allowReauthentication = $null -ne $script:MySession
        Connect-JobCanCloudAttendance -Quiet:$Quiet
        $Recordable = Test-CanRecord rest_end -AllowReauthentication:$allowReauthentication -Quiet:$Quiet
        if ($Recordable) {
            Send-TimeRecord -TimeRecordEvent rest_end -AditGroupId $AditGroupId -Quiet:$Quiet
        }
    }

    end {
        if ($Recordable) {
            Write-JobCanMessage 'finished rest!! 😭' -Quiet:$Quiet
        }
        else {
            Write-JobCanMessage 'Cannot record. A break cannot end now. 😅' -Quiet:$Quiet
        }
    }
}

function Assert-UniquePunchForm {
    param(
        [Parameter(Mandatory)]
        [PunchHistoryRow[]] $Rows
    )

    # NOTE: Remark forms can repeat the punch ID. Only inspect the action column.
    $forms = [Collections.Generic.HashSet[string]]::new()
    $punches = [Collections.Generic.HashSet[string]]::new()
    $Rows | ForEach-Object {
        $script:HtmlFormTag.Matches($_.Actions) | ForEach-Object {
            $tag = $_.Value
            $name = $_.Groups['tag'].Value
            if ($name -eq 'form' -and !$_.Groups['end'].Length) {
                $id = Get-HtmlAttribute $tag id
                if ($id -and !$forms.Add($id)) {
                    throw 'Duplicate punch form.'
                }
            }
            elseif ($name -eq 'input' -and (Get-HtmlAttribute $tag name) -ceq 'adit_id') {
                if (!$punches.Add((Get-HtmlAttribute $tag value))) {
                    throw 'Duplicate punch ID.'
                }
            }
        }
    }
}

function Assert-RemovalAction {
    param(
        [Parameter(Mandatory)]
        [HtmlRegion] $Form,
        [Parameter(Mandatory)]
        [string] $ButtonId,
        [switch] $Deleted
    )

    $buttons = @($script:HtmlTag.Matches($Form.Inner) | Where-Object {
            $_.Groups['tag'].Value -in 'a', 'button' -and !$_.Groups['end'].Length
        } | Where-Object { (Get-HtmlAttribute $_.Value id) -cmatch '^delete-[0-9]+_button\z' })
    if ($Deleted) {
        if ($buttons.Count) {
            throw 'The punch still has a delete action.'
        }
        return
    }
    if ($buttons.Count -ne 1) {
        throw 'Missing or ambiguous punch delete action.'
    }

    $tag = $buttons[0].Value
    $name = $buttons[0].Groups['tag'].Value
    $button = Find-HtmlRegion -Content $Form.Inner -Tag $name -Id $ButtonId -RequireUnique
    $label = [Net.WebUtility]::HtmlDecode($script:HtmlTag.Replace($button.Inner, '')).Trim()
    if ($label -cne '削除') {
        throw 'Unexpected punch delete label.'
    }

    $disabled = $tag -match '\sdisabled[\s=>]' -or (Get-HtmlAttribute $tag aria-disabled) -eq 'true'
    $classes = (Get-HtmlAttribute $tag class) -split '\s+'
    if ($disabled -or 'disabled' -in $classes) {
        throw 'Disabled punch delete action.'
    }
}

function Test-RemovalFieldMatch {
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [hashtable] $Actual,
        [Parameter(Mandatory)]
        [hashtable] $Expected
    )

    $different = $Expected.Keys | Where-Object { $Actual[$_] -cne $Expected[$_] }
    return !$different
}

function Get-RemovalForm {
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [string] $Actions,
        [switch] $Deleted
    )

    $forms = @($script:HtmlTag.Matches($Actions) | Where-Object {
            $_.Groups['tag'].Value -eq 'form' -and !$_.Groups['end'].Length
        })
    if ($forms.Count -ne 1 -or (Get-HtmlAttribute $forms[0].Value method) -ne 'POST') {
        throw 'Invalid punch form.'
    }
    $id = Get-HtmlAttribute $forms[0].Value id
    if ($id -cnotmatch '^logs-form-([0-9]+)\z') {
        throw 'Invalid punch form ID.'
    }
    $buttonId = "delete-$($Matches[1])_button"
    $form = Find-HtmlRegion -Content $Actions -Tag form -Id $id -RequireUnique
    Assert-RemovalAction -Form $form -ButtonId $buttonId -Deleted:$Deleted

    $fields = Get-HtmlForm -Content $form.Inner
    $names = 'token', 'year', 'month', 'day', 'client_id', 'employee_id', 'minutes', 'adit_id', 'type'
    Get-HtmlFieldValue -Inputs $fields.Inputs -Names $names -CaseSensitive -Description 'punch field'
}

function Get-RemovalRequestBody {
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [string] $Content,
        [Parameter(Mandatory)]
        [datetime] $Date,
        [Parameter(Mandatory)]
        [string] $Time,
        [Parameter(Mandatory)]
        [string] $Event
    )

    $rows = @(Get-PunchHistory -Content $Content -Date $Date -IncludeActions |
            Where-Object { $_.Event -eq $Event -and $_.Time -eq $Time })
    if ($rows.Count -ne 1) {
        throw 'Expected a single matching punch.'
    }
    $body = Get-RemovalForm -Actions $rows[0].Actions
    $edit = Get-AttendanceEditForm -Content $Content
    $firstToken = (Get-HtmlForm -Content $Content).Inputs |
        Where-Object { (Get-HtmlAttribute $_ name) -ceq 'token' } | Select-Object -First 1
    if ($body.token -cne (Get-HtmlAttribute $firstToken value)) {
        throw 'Unexpected page token.'
    }

    $minutes = [int]$Time.Substring(0, 2) * 60 + [int]$Time.Substring(3)
    $expected = @{
        token = $edit.Token
        client_id = $edit.ClientId
        employee_id = $edit.EmployeeId
        year = [string]$Date.Year
        month = [string]$Date.Month
        day = [string]$Date.Day
        minutes = [string]$minutes
    }
    if (!(Test-RemovalFieldMatch -Actual $body -Expected $expected)) {
        throw 'Punch fields do not match the selected record.'
    }

    $validId = $body.adit_id -cmatch '^[1-9][0-9]*\z'
    $knownType = $body.type -cin 'a', 'm'
    if (!$validId -or !$knownType) {
        throw 'Invalid punch ID or type.'
    }
    return $body
}

function Test-RemovalResult {
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [pscustomobject] $Result,
        [Parameter(Mandatory)]
        [hashtable] $Body,
        [Parameter(Mandatory)]
        [string] $Time
    )

    if ($Result.error -or $Result.log_table -isnot [string]) {
        return $false
    }
    $content = '<div id="logs-table">' + $Result.log_table + '</div>'
    $removed = @(Get-PunchHistoryRow -Content $content -IncludeActions | Where-Object {
            $_.Time -eq $Time -and $_.IsDeleted()
        } | ForEach-Object { Get-RemovalForm -Actions $_.Actions -Deleted } |
        Where-Object { $_.adit_id -ceq $Body.adit_id })
    if ($removed.Count -ne 1) {
        return $false
    }
    $expected = $Body.Clone()
    $expected.Remove('token')
    return Test-RemovalFieldMatch -Actual $removed[0] -Expected $expected
}
