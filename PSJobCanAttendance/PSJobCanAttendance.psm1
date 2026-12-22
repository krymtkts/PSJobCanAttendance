# The location of the file that we'll store the Access Token SecureString
# which cannot/should not roam with the user.
[string] $script:JCCredentialPath = [System.IO.Path]::Combine(
    [System.Environment]::GetFolderPath('LocalApplicationData'),
    'krymtkts',
    'PSJobCanAttendance',
    'credential')

$script:LocaleEN = New-Object System.Globalization.CultureInfo('en-US') #English (US) Locale

class JCCredentialStore {
    [string] $EmailOrStaffCode
    [SecureString] $Password
    JCCredentialStore(
        [string] $EmailOrStaffCode,
        [SecureString] $Password
    ) {
        $this.EmailOrStaffCode = $EmailOrStaffCode
        $this.Password = $Password
    }
}

$script:JCCredential = $null
$script:MySession = $null

function Set-JobCanAuthentication {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [PSCredential] $Credential
    )

    if (-not $Credential) {
        $message = 'Please provide your JobCan user and password.'
        $message = $message + "These credential is being cached into $script:JCCredentialPath. To clear caching, call Clear-JobCanAuthentication."
        $Credential = Get-Credential -Message $message
    }
    $store = @{
        EmailOrStaffCode = $Credential.UserName;
        Password = $Credential.Password | ConvertFrom-SecureString;
    }

    if ($PSCmdlet.ShouldProcess($script:JCCredentialPath)) {
        $script:JCCredential = [JCCredentialStore]::new(
            $Credential.UserName, $Credential.Password)
        $script:MySession = $null
        New-Item -Path $script:JCCredentialPath -Force | Out-Null
        $store | ConvertTo-Json -Compress | Set-Content -Path $script:JCCredentialPath -Force
    }
}

function Restore-JobCanAuthentication {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
    )

    if ($script:JCCredential) {
        return
    }
    $content = Get-Content -Path $script:JCCredentialPath -ErrorAction Ignore
    if ([String]::IsNullOrEmpty($content)) {
        Set-JobCanAuthentication
    }
    else {
        try {
            $cred = $content | ConvertFrom-Json
            $script:JCCredential = [JCCredentialStore]::new(
                $cred.EmailOrStaffCode, ($cred.PassWord | ConvertTo-SecureString)
            )
            return
        }
        catch {
            Write-Error 'Invalid SecureString stored for this module. Use Set-JobCanAuthentication to update it.'
        }
    }
}

function Clear-JobCanAuthentication {
    [CmdletBinding(SupportsShouldProcess)]
    param(
    )

    if (!$PSCmdlet.ShouldProcess($script:JCCredentialPath)) {
        return
    }
    $script:MySession = $null
    $script:JCCredential = $null
    Remove-Item -Path $script:JCCredentialPath -Force -ErrorAction SilentlyContinue
}

function Write-JobCanMessage {
    param(
        [Parameter(Mandatory)]
        [string] $Message,
        [switch] $Quiet
    )

    if (-not $Quiet) {
        Write-Host $Message
    }
}

function Get-DateForDisplay {
    [CmdletBinding()]
    param (
        [Parameter(HelpMessage = 'The value of date time to format.')]
        [DateTime]
        $Date = (Get-Date)
    )

    $Date.ToString('yyyy-MM-dd(ddd) HH:mm:ss K', $script:LocaleEN)
}


function Invoke-JobCanLoginRequest {
    param([hashtable] $Request)

    try {
        $response = Invoke-WebRequest @Request -Verbose:$false
    }
    catch {
        # NOTE: The response body in a web exception may contain credentials or tokens.
        throw "JobCan sign-in request failed ($($Request.Method))."
    }
    Write-Verbose "Sign-in $($Request.Method.ToUpperInvariant()) HTTP $([int]$response.StatusCode)"
    return $response.Content -replace '(?is)<!--.*?-->|<(script|style)\b[^>]*>.*?</\1>', ''
}

function Get-LoginAttribute {
    param([string] $Tag, [string] $Name)

    [regex]::Matches($Tag, '(?s)\s+([\w:-]+)\s*=\s*(["''])(.*?)\2') |
        Where-Object { $_.Groups[1].Value -eq $Name } |
        Select-Object -First 1 |
        ForEach-Object { [Net.WebUtility]::HtmlDecode($_.Groups[3].Value) }
}

function Test-JobCanOtpPrompt {
    param([string] $Content)

    $otpInput = [regex]::Matches($Content, '(?is)<input\b[^>]*>') |
        Where-Object {
            (Get-LoginAttribute $_.Value 'id') -eq 'user_otp_attempt' -or
            (Get-LoginAttribute $_.Value 'name') -eq 'user[otp_attempt]'
        } |
        Select-Object -First 1
    return [bool]$otpInput
}

function Find-AuthToken {
    [CmdletBinding()]
    [OutputType([String])]
    param (
        [Parameter(Mandatory)]
        [String]
        $Content,
        [Parameter(Mandatory)]
        [String]
        $Id
    )

    $forms = @([regex]::Matches($Content, '(?is)(<form\b[^>]*>)(.*?)</form\s*>') | Where-Object {
            (Get-LoginAttribute $_.Groups[1].Value 'id') -eq $Id
        })
    # NOTE: JobCan reuses new_user for a second form without a password field.
    if ($Id -eq 'new_user') {
        $forms = @($forms | Where-Object {
                $inputs = [regex]::Matches($_.Groups[2].Value, '(?is)<input\b[^>]*>')
                $inputs.Where({ (Get-LoginAttribute $_.Value 'name') -eq 'user[password]' }, 'First').Count -gt 0
            })
    }
    if ($forms.Count -ne 1) {
        throw "Missing or ambiguous CSRF form: $Id."
    }

    $fields = $forms[0].Groups[2].Value
    if ($Id -eq 'edit_user' -and !(Test-JobCanOtpPrompt $fields)) {
        throw 'OTP input and CSRF token must belong to the same form.'
    }
    $tokens = @([regex]::Matches($fields, '(?is)<input\b[^>]*>') | Where-Object {
            (Get-LoginAttribute $_.Value 'name') -eq 'authenticity_token'
        })
    if ($tokens.Count -ne 1) {
        throw "Missing or ambiguous CSRF token for $Id."
    }
    $value = Get-LoginAttribute $tokens[0].Value 'value'
    if ([string]::IsNullOrWhiteSpace($value)) {
        throw "Empty CSRF token for $Id."
    }
    return $value
}

function Set-JobCanOtpProvider {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [scriptblock]
        $OtpProvider
    )
    if ($PSCmdlet.ShouldProcess('JobCan OTP provider')) {
        $script:OtpProvider = $OtpProvider
    }
}

function Clear-JobCanOtpProvider {
    [CmdletBinding()]
    param()
    $script:OtpProvider = $null
}

function ConvertFrom-SecureStringAsPlainText {
    [CmdletBinding()]
    param (
        [Parameter(Mandatory,
            ValueFromPipeline)]
        [SecureString]
        $SecureString
    )
    if ((Get-Command ConvertFrom-SecureString).Parameters['AsPlainText']) {
        return ConvertFrom-SecureString -SecureString $SecureString -AsPlainText
    }
    # NOTE: This is a workaround for Windows PowerShell.
    $BSTR = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($SecureString)
    $PlainText = [System.Runtime.InteropServices.Marshal]::PtrToStringAuto($BSTR)
    [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($BSTR)
    return $PlainText
}

function Connect-JobCanCloudAttendance {
    [CmdletBinding()]
    param(
        [switch] $Quiet
    )
    end {
        if ($script:MySession) {
            return
        }
        if (!$script:JCCredential) {
            throw 'No credential found. run Set-JobCanAuthentication to set login information of JobCan.'
        }
        Write-JobCanMessage 'Trying to connect JobCan Attendance...' -Quiet:$Quiet
        $session = [Microsoft.PowerShell.Commands.WebRequestSession]::new()
        $Login = 'https://id.jobcan.jp/users/sign_in'
        $NewSessionParams = @{
            Method = 'Get'
            Uri = $Login
            WebSession = $session
        }
        $LoginPage = Invoke-JobCanLoginRequest $NewSessionParams
        $AuthToken = Find-AuthToken -Content $LoginPage -Id new_user

        $LoginParams = @{
            Method = 'Post'
            Uri = $Login
            WebSession = $session
            Body = @{
                'authenticity_token' = $AuthToken
                'user[email]' = $script:JCCredential.EmailOrStaffCode
                'user[password]' = $script:JCCredential.Password | ConvertFrom-SecureStringAsPlainText
                'app_key' = 'atd'
                'commit' = 'Login'
            }
        }
        $LoginPage = Invoke-JobCanLoginRequest $LoginParams
        if (Test-JobCanOtpPrompt $LoginPage) {
            $OtpToken = Find-AuthToken -Content $LoginPage -Id edit_user
            $LoginParams = @{
                Method = 'Post'
                Uri = $Login
                WebSession = $session
                Body = @{
                    'authenticity_token' = $OtpToken
                    'user[otp_attempt]' = if ($script:OtpProvider) {
                        $script:OtpProvider.Invoke()
                    }
                    else {
                        Read-Host -Prompt 'Two-Factor Authentication: '
                    }
                    'commit' = 'Authenticate'
                }
            }
            $LoginPage = Invoke-JobCanLoginRequest $LoginParams
        }

        if ($LoginPage -notmatch 'アカウント情報' -or (Test-JobCanOtpPrompt $LoginPage)) {
            throw "Login failed. $(Get-DateForDisplay)"
        }

        $Params = @{
            Method = 'Get'
            Uri = 'https://ssl.jobcan.jp/jbcoauth/login'
            WebSession = $session
        }
        try {
            $response = Invoke-WebRequest @Params -ErrorAction Stop -Verbose:$false
        }
        catch {
            throw 'JobCan attendance request failed.'
        }
        Write-Verbose "Attendance sign-in GET HTTP $([int]$response.StatusCode)"
        $uri = $response.BaseResponse.RequestMessage.RequestUri
        if (!$uri) {
            $uri = $response.BaseResponse.ResponseUri # Windows PowerShell 5.1
        }
        if ($uri.Authority -ne 'ssl.jobcan.jp' -or $uri.Scheme -ne 'https' -or $uri.AbsolutePath -like '/login/*') {
            throw 'JobCan attendance sign-in failed.'
        }
        $script:MySession = $session
        Write-JobCanMessage "Login succeed. $(Get-DateForDisplay)" -Quiet:$Quiet
    }
}

function Get-AttendanceCellText {
    param([string] $Html)

    [Net.WebUtility]::HtmlDecode(($Html -replace '<[^>]*>', '')).Trim()
}

function Get-AttendanceRowDate {
    param([string] $Cell)

    # NOTE: The date menu also contains holiday and overtime links with different query keys.
    $dates = foreach ($link in [regex]::Matches($Cell, '(?is)\bhref\s*=\s*["'']([^"'']+)["'']')) {
        $url = [Net.WebUtility]::HtmlDecode($link.Groups[1].Value)
        $parts = @{}
        foreach ($pair in [regex]::Matches($url, '[?&](year|month|day)=(\d+)(?=[&#]|$)')) {
            $parts[$pair.Groups[1].Value] = [int]$pair.Groups[2].Value
        }
        if ($parts.Count -eq 3) {
            try {
                [datetime]::new($parts.year, $parts.month, $parts.day)
            }
            catch {
                throw 'Invalid attendance date.'
            }
        }
    }
    $unique = @($dates | Sort-Object -Unique)
    if ($unique.Count -ne 1) {
        throw 'Missing or ambiguous attendance date.'
    }
    $date = $unique[0]
    $label = Get-AttendanceCellText $Cell
    if ($label -match '^(\d{1,2})/(\d{1,2})(?!\d)' -and
        ($date.Month -ne [int]$Matches[1] -or $date.Day -ne [int]$Matches[2])) {
        throw 'Attendance date does not match the displayed date.'
    }
    return $date
}

function Find-AttendanceRecord {
    [CmdletBinding()]
    [OutputType([Hashtable])]
    param (
        [Parameter(Mandatory)]
        [String]
        $Content
    )

    # NOTE: Only interpret flat tables. Determine column positions from their visible headings.
    $required = '日付', '出勤時刻', '退勤時刻', '勤怠状況'
    $result = $null
    $html = $Content -replace '(?is)<!--.*?-->|<(script|style)\b[^>]*>.*?</\1>', ''
    foreach ($table in [regex]::Matches($html, '(?is)<table\b[^>]*>(.*?)</table>')) {
        $body = $table.Groups[1].Value -replace '(?is)<tfoot\b[^>]*>.*?</tfoot>', ''
        $rows = [regex]::Matches($body, '(?is)<tr\b[^>]*>(.*?)</tr>')
        if (!$rows.Count) { continue }
        $headers = [regex]::Matches($rows[0].Groups[1].Value, '(?is)<th\b[^>]*>(.*?)</th>')
        $columns = @{}
        $duplicate = $false
        for ($i = 0; $i -lt $headers.Count; $i++) {
            $label = (Get-AttendanceCellText $headers[$i].Groups[1].Value) -replace '\s', ''
            if ($label -in $required) {
                if ($columns.ContainsKey($label)) { $duplicate = $true }
                $columns[$label] = $i
            }
        }
        if ($columns.Count -ne $required.Count) { continue }
        if ($duplicate) { throw 'Duplicate attendance heading.' }
        if ($null -ne $result) { throw 'Multiple attendance tables found.' }
        $result = @{}
        for ($i = 1; $i -lt $rows.Count; $i++) {
            $row = $rows[$i].Groups[1].Value
            $cells = [regex]::Matches($row, '(?is)<td\b[^>]*>(.*?)</td>')
            if ($cells.Count -ne $headers.Count) { throw 'Unexpected attendance column count.' }
            $date = Get-AttendanceRowDate $cells[$columns['日付']].Groups[1].Value
            if ($result.ContainsKey($date)) { throw 'Duplicate attendance date.' }
            $start = Get-AttendanceCellText $cells[$columns['出勤時刻']].Groups[1].Value
            $end = Get-AttendanceCellText $cells[$columns['退勤時刻']].Groups[1].Value
            if ($end -eq '(勤務中)' -and $start) { $end = '' }
            $timePattern = '^(?:(?:[0-3][0-9]|4[0-7]):[0-5][0-9])?$'
            if ($start -notmatch $timePattern -or $end -notmatch $timePattern) {
                throw 'Unrecognized attendance time.'
            }
            $result[$date] = [PSCustomObject]@{
                Date = $date
                Start = $start
                End = $end
                Status = Get-AttendanceCellText $cells[$columns['勤怠状況']].Groups[1].Value
            }
        }
    }
    if ($null -eq $result -or $result.Count -eq 0) { throw 'No attendance rows found.' }
    return $result
}

function Get-AttendancePage {
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [uri] $Uri,
        [switch] $AllowReauthentication,
        [switch] $Quiet
    )

    for ($attempt = 0; $attempt -le 1; $attempt++) {
        try {
            $response = Invoke-WebRequest -Method Get -Uri $Uri.AbsoluteUri -WebSession $script:MySession -ErrorAction Stop -Verbose:$false
        }
        catch {
            throw [System.InvalidOperationException]::new('Failed to get time record.', $_.Exception)
        }
        Write-Verbose "Attendance GET HTTP $([int]$response.StatusCode)"
        $base = $response.BaseResponse
        $finalUri = if ($base.PSObject.Properties['RequestMessage']) {
            $base.RequestMessage.RequestUri
        }
        else {
            $base.ResponseUri # Windows PowerShell 5.1
        }
        if (!$finalUri -or $finalUri.Scheme -ne 'https' -or $finalUri.Authority -ne 'ssl.jobcan.jp') {
            throw 'Unexpected JobCan attendance response URL.'
        }
        if ($finalUri.AbsolutePath.TrimEnd('/') -ceq $Uri.AbsolutePath.TrimEnd('/')) {
            return $response.Content
        }
        if ($finalUri.AbsolutePath -cne '/login/pc-employee-global') {
            throw 'Unexpected JobCan attendance response URL.'
        }

        $script:MySession = $null
        if (!$AllowReauthentication -or $attempt -gt 0) {
            throw 'JobCan attendance session expired.'
        }
        Connect-JobCanCloudAttendance -Quiet:$Quiet
    }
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
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [string] $Content
    )

    $html = $Content -replace '(?is)<!--.*?-->|<(script|style)\b[^>]*>.*?</\1\s*>', ''
    $lists = @([regex]::Matches($html, '(?is)<div\b[^>]*>') | Where-Object {
            (Get-LoginAttribute $_.Value 'id') -ceq 'logs-table'
        })
    if ($lists.Count -ne 1) {
        throw 'Cannot determine punch eligibility: missing or ambiguous punch history.'
    }
    $tail = $html.Substring($lists[0].Index + $lists[0].Length)
    # Only the explicit empty state means there are no punches.
    if ($tail -match '^\s*<div\b[^>]*\bjbc-text-muted\b[^>]*>\s*打刻一覧\s*</div>\s*</div>') {
        return
    }
    $table = [regex]::Match($tail, '(?is)^\s*(?<wrap><div\b[^>]*>\s*)?<table\b[^>]*>(.*?)</table>\s*(?(wrap)</div>\s*)</div>')
    $rows = [regex]::Matches($table.Groups[1].Value, '(?is)<tr\b[^>]*>(.*?)</tr>')
    if ($rows.Count -lt 2 -or $rows.Count -ne [regex]::Matches($table.Value, '(?i)<tr\b').Count) {
        throw 'Cannot determine punch eligibility: invalid punch history.'
    }
    $headers = [regex]::Matches($rows[0].Groups[1].Value, '(?is)<th\b[^>]*>(.*?)</th>')
    $columns = @{}
    for ($i = 0; $i -lt $headers.Count; $i++) {
        $label = (Get-AttendanceCellText $headers[$i].Groups[1].Value) -replace '\s', ''
        if ($label -in '打刻区分', '時刻', '修正・削除・取下げ') {
            $columns.Add($label, $i)
        }
    }
    if ($columns.Count -ne 3) {
        throw 'Cannot determine punch eligibility: missing punch history columns.'
    }

    $rows | Select-Object -Skip 1 | ForEach-Object {
        $cells = [regex]::Matches($_.Groups[1].Value, '(?is)<td\b[^>]*>(.*?)</td>')
        if ($cells.Count -ne $headers.Count) {
            throw 'Cannot determine punch eligibility: unexpected punch history row.'
        }
        $clock = $cells[$columns['時刻']].Groups[1].Value
        [PSCustomObject]@{
            Event = Get-AttendanceCellText $cells[$columns['打刻区分']].Groups[1].Value
            Time = Get-AttendanceCellText $clock
            Status = Get-AttendanceCellText $cells[$columns['修正・削除・取下げ']].Groups[1].Value
            HasStrike = $clock -match '<s\b'
            IsFullyStruck = $clock -match '^\s*<s>\d\d:\d\d</s>\s*(?:<br\s*/?>)?\s*$'
        }
    }
}

function Get-PunchHistory {
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [string] $Content,
        [Parameter(Mandatory)]
        [datetime] $Date
    )

    $fields = Get-AttendanceEditField -Content $Content -Names year, month, day
    if ($fields.year -cnotmatch '^[0-9]{4}$' -or $fields.month -cnotmatch '^[0-9]{1,2}$' -or
        $fields.day -cnotmatch '^[0-9]{1,2}$' -or $Date.Year -ne [int]$fields.year -or
        $Date.Month -ne [int]$fields.month -or $Date.Day -ne [int]$fields.day) {
        throw 'Cannot determine punch eligibility: unexpected history date.'
    }

    Get-PunchHistoryRow -Content $Content | ForEach-Object {
        if ($_.Time -notmatch '^(?:[0-3][0-9]|4[0-7]):[0-5][0-9]$') {
            throw 'Cannot determine punch eligibility: invalid punch time.'
        }
        if (!$_.Event -and $_.IsFullyStruck -and $_.Status -eq '-') {
            return
        }
        if ($_.Event -notin '出勤', '退勤', '休憩開始', '休憩終了' -or $_.HasStrike -or
            ($_.Status -replace '\s', '') -notmatch '^(?:承認済み|-)(?:通信中)?(?:修正)?(?:削除)?$') {
            throw 'Cannot determine punch eligibility: unknown or pending punch.'
        }
        [PSCustomObject]@{ Event = $_.Event; Time = $_.Time }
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
        [string] $FailureMessage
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
}

function Send-TimeRecord {
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [ValidateSet('work_start', 'work_end', 'rest_start', 'rest_end')]
        $TimeRecordEvent,
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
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
        $inputs = @([regex]::Matches($content, '(?is)<input\b[^>]*>') | Where-Object {
                (Get-LoginAttribute $_.Value 'name') -eq 'token'
            })
        if ($inputs.Count -ne 1) {
            throw 'Missing or ambiguous punch token.'
        }
        $Token = Get-LoginAttribute $inputs[0].Value 'value'
        if ([string]::IsNullOrWhiteSpace($Token)) {
            throw 'Empty punch token.'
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
        Write-JobCanMessage "Succeed to send time record. $TimeRecordEvent $(Get-DateForDisplay)" -Quiet:$Quiet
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

    $html = $Content -replace '(?is)<!--.*?-->|<(script|style)\b[^>]*>.*?</\1\s*>', ''
    $forms = @([regex]::Matches($html, '(?is)<form\b[^>]*>') | Where-Object {
            (Get-LoginAttribute $_.Value 'id') -ceq 'modifyForm'
        })
    if ($forms.Count -ne 1) {
        throw 'Missing or ambiguous attendance edit form.'
    }

    $form = $forms[0]
    $action = Get-LoginAttribute $form.Value 'action'
    if ((Get-LoginAttribute $form.Value 'method') -ne 'POST' -or
        !$action -or ($action -split '[?#]', 2)[0] -cnotmatch '/adit/insert/?$') {
        throw 'Unexpected attendance edit form target.'
    }

    # Stop at the next form boundary so a missing closing tag cannot mix fields.
    $tail = $html.Substring($form.Index + $form.Length)
    $boundary = [regex]::Match($tail, '(?i)</?form\b[^>]*>')
    if (!$boundary.Value.StartsWith('</')) {
        throw 'Unclosed attendance edit form.'
    }
    $inputs = [regex]::Matches($tail.Substring(0, $boundary.Index), '(?is)<input\b[^>]*>')
    $fields = @{}
    $Names | ForEach-Object {
        $name = $_
        $items = @($inputs | Where-Object { (Get-LoginAttribute $_.Value 'name') -ceq $name })
        if ($items.Count -ne 1) {
            throw "Missing or ambiguous attendance edit field: $name."
        }
        $value = Get-LoginAttribute $items[0].Value 'value'
        if ([string]::IsNullOrWhiteSpace($value)) {
            throw "Empty attendance edit field: $name."
        }
        $fields[$name] = $value
    }
    return $fields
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
        [ValidateNotNullOrEmpty()]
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
        Write-JobCanMessage "Succeed to send time record. $TimeRecordEvent $($Body.year)-$($Body.month)-$($Body.day) $($Body.time)" -Quiet:$Quiet
    }
}

function Send-JobCanBeginningWork {
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]
        $AditGroupId,
        [switch] $Quiet
    )
    begin {
        Write-JobCanMessage 'try to begin work.' -Quiet:$Quiet
    }

    process {
        Restore-JobCanAuthentication
        $allowReauthentication = $null -ne $script:MySession
        Connect-JobCanCloudAttendance -Quiet:$Quiet
        $Recordable = Test-CanRecord work_start -AllowReauthentication:$allowReauthentication -Quiet:$Quiet
        if ($Recordable) {
            Send-TimeRecord -TimeRecordEvent work_start -AditGroupId $AditGroupId -Quiet:$Quiet
        }
    }

    end {
        if ($Recordable) {
            Write-JobCanMessage 'began work!! 😪' -Quiet:$Quiet
        }
        else {
            Write-JobCanMessage "Cannot record. It's already begun. 😅" -Quiet:$Quiet
        }
    }
}

function Send-JobCanFinishingWork {
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]
        $AditGroupId,
        [switch] $Quiet
    )
    begin {
        Write-JobCanMessage 'try to finish work.' -Quiet:$Quiet
    }

    process {
        Restore-JobCanAuthentication
        $allowReauthentication = $null -ne $script:MySession
        Connect-JobCanCloudAttendance -Quiet:$Quiet
        $Recordable = Test-CanRecord work_end -AllowReauthentication:$allowReauthentication -Quiet:$Quiet
        if ($Recordable) {
            Send-TimeRecord -TimeRecordEvent work_end -AditGroupId $AditGroupId -Quiet:$Quiet
        }
    }

    end {
        if ($Recordable) {
            Write-JobCanMessage 'finished work!! 🍻' -Quiet:$Quiet
        }
        else {
            Write-JobCanMessage 'Cannot record. It was already over. 😅' -Quiet:$Quiet
        }
    }
}

function Send-JobCanBeginningRest {
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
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
        [Parameter(Mandatory)]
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

function Edit-JobCanAttendance {
    [CmdletBinding()]
    param (
        [Parameter(Mandatory,
            ValueFromPipelineByPropertyName)]
        [ValidateSet('work_start', 'work_end', 'rest_start', 'rest_end')]
        $TimeRecordEvent,
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]
        $AditGroupId,
        [Parameter(Mandatory,
            Position = 0,
            ValueFromPipeline,
            ValueFromPipelineByPropertyName
        )]
        [ValidateNotNullOrEmpty()]
        [DateTime[]]
        $RecordTime,
        [Parameter()]
        [string]
        $Notice = '',
        [Parameter(ValueFromPipelineByPropertyName)]
        [switch]
        $AfterMidnight,
        [switch] $Quiet
    )
    begin {
        Write-JobCanMessage 'start editing.' -Quiet:$Quiet
        Restore-JobCanAuthentication
        $allowReauthentication = $null -ne $script:MySession
        Connect-JobCanCloudAttendance -Quiet:$Quiet
        $Params = @{
            AditGroupId = $AditGroupId
            Notice = $Notice
        }
    }

    process {
        $RecordTime | ForEach-Object { [PSCustomObject]@{
                TimeRecordEvent = $TimeRecordEvent
                RecordTime = $_
                AfterMidnight = [bool]$AfterMidnight
            }
        } | Edit-TimeRecord @Params -AllowReauthentication:$allowReauthentication -Quiet:$Quiet
        $allowReauthentication = $false
        $Completed = $true
    }

    end {
        if ($Completed) {
            Write-JobCanMessage 'editing completed!! 👍' -Quiet:$Quiet
        }
    }
}

function Get-JobCanAttendance {
    [CmdletBinding()]
    [OutputType([PSCustomObject[]])]
    param (
        [Parameter(
            Position = 0,
            ValueFromPipeline
        )]
        [DateTime]
        $Date,
        [switch] $Quiet
    )

    begin {
        Write-JobCanMessage 'try to get attendances.' -Quiet:$Quiet
        Restore-JobCanAuthentication
        $allowReauthentication = $null -ne $script:MySession
        Connect-JobCanCloudAttendance -Quiet:$Quiet
        if (-not $Date) {
            $Date = Get-Date
        }
    }

    process {
        $Records = Get-AttendanceRecord -Date $Date -AllowReauthentication:$allowReauthentication -Quiet:$Quiet
        $allowReauthentication = $false
        $Result = @()
        $Records.Keys | Sort-Object | ForEach-Object {
            $Result += [PSCustomObject]@{
                Date = $_.ToString('yyyy-MM-dd')
                Start = $Records[$_].Start
                End = $Records[$_].End
                Status = $Records[$_].Status
            }
        } -End { $Result }
    }
}

# NOTE: Utility functions.

function Get-DaysInMonth {
    [CmdletBinding()]
    param(
        [Parameter(
            Position = 0,
            ValueFromPipeline
        )]
        [ValidateNotNull()]
        [datetime]
        $Date = (Get-Date),
        [Parameter()]
        [ValidateNotNull()]
        [datetime[]]$ExcludeDates = @(),
        [Parameter()]
        [ValidateNotNull()]
        [int[]]$ExcludeWeekDays = @(0, 6),
        [Parameter()]
        [ValidateNotNull()]
        [System.Globalization.Calendar]$Calendar = [System.Globalization.CultureInfo]::InvariantCulture.Calendar
    )
    process {
        $daysInMonth = $Calendar.GetDaysInMonth($Date.Year, $Date.Month)
        1..$daysInMonth | ForEach-Object {
            [datetime]::new($Date.Year, $Date.Month, $_)
        } | Where-Object {
            ($_.Date -notin $ExcludeDates) -and ($_.DayOfWeek -notin $ExcludeWeekDays)
        }
    }
}

#pragma warning disable PSUseShouldProcessForStateChangingFunctions
function New-JobCanAttendanceRecord {
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'No state changing operation.')]
    param (
        [Parameter(Mandatory,
            ValueFromPipelineByPropertyName)]
        [ValidateSet('work_start', 'work_end', 'rest_start', 'rest_end')]
        [string]
        $TimeRecordEvent,
        [Parameter(Mandatory,
            Position = 0,
            ValueFromPipeline,
            ValueFromPipelineByPropertyName
        )]
        [ValidateNotNull()]
        [datetime]
        $Date,
        [Parameter(
            ValueFromPipelineByPropertyName
        )]
        [ValidateNotNull()]
        [int]
        $Hour,
        [Parameter(
            ValueFromPipelineByPropertyName
        )]
        [ValidateNotNull()]
        [int]
        $Minute,
        [Parameter(ValueFromPipelineByPropertyName)]
        [switch]
        $AfterMidnight
    )
    process {
        # NOTE: use redundant syntax to support Windows PowerShell.
        $h = if ($Hour -ne $null) { $Hour } else { $Date.Hour }
        $m = if ($Minute -ne $null) { $Minute } else { $Date.Minute }
        [PSCustomObject]@{
            TimeRecordEvent = $TimeRecordEvent
            RecordTime = Get-Date -Date $Date -Hour $h -Minute $m -Second 0
            AfterMidnight = [bool]$AfterMidnight
        }
    }
}
#pragma warning restore PSUseShouldProcessForStateChangingFunctions
