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
$script:JCSession = $null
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
        $response = Invoke-WebRequest @Request
    }
    catch {
        # NOTE: The response body in a web exception may contain credentials or tokens.
        throw "JobCan sign-in request failed ($($Request.Method))."
    }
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
    if ($PSCmdlet.ShouldProcess("set otp provider. '$OtpProvider'")) {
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
    )
    end {
        if ($script:MySession) {
            return
        }
        if (!$script:JCCredential) {
            throw 'No credential found. run Set-JobCanAuthentication to set login information of JobCan.'
        }
        Write-Host 'Trying to connect JobCan Attendance...'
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
            $response = Invoke-WebRequest @Params -ErrorAction Stop
        }
        catch {
            throw 'JobCan attendance request failed.'
        }
        $uri = $response.BaseResponse.RequestMessage.RequestUri
        if (!$uri) {
            $uri = $response.BaseResponse.ResponseUri # Windows PowerShell 5.1
        }
        if ($uri.Authority -ne 'ssl.jobcan.jp' -or $uri.Scheme -ne 'https' -or $uri.AbsolutePath -like '/login/*') {
            throw 'JobCan attendance sign-in failed.'
        }
        $script:MySession = $session
        Write-Host "Login succeed. $(Get-DateForDisplay)"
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

function Get-AttendanceRecord {
    [CmdletBinding()]
    param (
        [Parameter(
            Position = 0,
            ValueFromPipeline
        )]
        [ValidateNotNullOrEmpty()]
        [DateTime]
        $Date = (Get-Date)
    )

    begin {
        Write-Verbose ($script:MySession | Out-String)
        Write-Verbose ($script:JCSession | Out-String)
    }

    process {
        $Year, $Month = $Date.Year, $Date.Month.ToString('00')
        $MyPage = "https://ssl.jobcan.jp/employee/attendance?year=$Year&month=$Month"
        $Params = @{
            Method = 'Get'
            Uri = $MyPage
            WebSession = $script:MySession
        }
        Write-Verbose ($Params | Out-String)
        try {
            $Res = Invoke-WebRequest @Params
            Write-Host "Succeed to get content. $(Get-DateForDisplay)"
            if (!$Res) {
                Write-Error "Failed to get content from  $Attendances."
                return
            }
            $Records = Find-AttendanceRecord -Content $Res.Content
            return $Records
        }
        catch {
            Write-Error 'Failed to get time record.'
            throw
        }
    }
}

function Test-CanRecord {
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [ValidateSet('work_start', 'work_end', 'rest_start', 'rest_end')]
        $TimeRecordEvent
    )
    process {
        $Today = (Get-Date).Date
        $Records = Get-AttendanceRecord -Date $Today
        if (-not $Records -or -not $Records.ContainsKey($Today)) {
            throw 'Cannot determine punch eligibility: no attendance record for today.'
        }

        $Record = $Records[$Today]
        if ($Record.End -and -not $Record.Start) {
            throw 'Cannot determine punch eligibility: clock-out without a clock-in.'
        }
        if ($TimeRecordEvent -eq 'work_start') {
            return -not $Record.Start
        }
        return $Record.Start -and -not $Record.End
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
        $Notice = ''
    )

    begin {
        Write-Verbose ($script:MySession | Out-String)
        Write-Verbose ($script:JCSession | Out-String)
    }

    process {
        $MyPage = 'https://ssl.jobcan.jp/employee'
        $NewSessionParams = @{
            Method = 'Get'
            Uri = $MyPage
            WebSession = $script:MySession
        }
        Write-Verbose ($NewSessionParams | Out-String)
        try {
            $Res = Invoke-WebRequest @NewSessionParams
        }
        catch {
            Write-Error "Failed to connect $MyPage. $_"
            throw
        }
        $inputs = @([regex]::Matches($Res.Content, '(?is)<input\b[^>]*>') | Where-Object {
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
        try {
            $Res = Invoke-WebRequest @LoginParams -ErrorAction Stop
        }
        catch {
            throw [System.InvalidOperationException]::new($failureMessage, $_.Exception)
        }
        if (!(Test-AttendanceSubmission -StatusCode $Res.StatusCode -Content $Res.Content)) {
            throw $failureMessage
        }
        Write-Host "Succeed to send time record. $TimeRecordEvent $(Get-DateForDisplay)"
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
        $AfterMidnight
    )

    begin {
        Write-Verbose ($script:MySession | Out-String)
        Write-Verbose ($script:JCSession | Out-String)

        $ModifyPage = 'https://ssl.jobcan.jp/employee/adit/modify/'
        $NewSessionParams = @{
            Method = 'Get'
            Uri = $ModifyPage
            WebSession = $script:MySession
        }
        Write-Verbose ($NewSessionParams | Out-String)
        try {
            $Res = Invoke-WebRequest @NewSessionParams
            $Match = $res.Content -split "`n" | Select-String -Pattern "name=`"token`".+value=`"(?<token>\S+)`">"
            $Token = $Match[0].Matches.Groups[1].Value
            $Match = $res.Content -split "`n" | Select-String -Pattern "client_id`".+?value=`"(?<client_id>\S+)`""
            $ClientId = $Match[0].Matches.Groups[1].Value
            $Match = $res.Content -split "`n" | Select-String -Pattern "employee_id`".+?value=`"(?<employee_id>\S+)`""
            $EmployeeId = $Match[0].Matches.Groups[1].Value
            Write-Verbose $Token
            Write-Verbose $ClientId
            Write-Verbose $EmployeeId
        }
        catch {
            Write-Error "Failed to connect $ModifyPage. $_"
            throw
        }
    }

    process {
        $TimeRecorder = 'https://ssl.jobcan.jp/employee/adit/insert'
        $BodyParams = @{
            TimeRecordEvent = $TimeRecordEvent
            RecordTime = $RecordTime
            Token = $Token
            ClientId = $ClientId
            EmployeeId = $EmployeeId
            AditGroupId = $AditGroupId
            Notice = $Notice
            AfterMidnight = $AfterMidnight
        }
        $Body = New-AttendanceEditRequestBody @BodyParams
        $RecordParams = @{
            Method = 'Post'
            Uri = $TimeRecorder
            WebSession = $MySession
            Body = $Body
        }
        Write-Verbose ($RecordParams | Out-String)
        Write-Verbose ($Body | Out-String)
        $failureMessage = "Could not confirm $TimeRecordEvent at $($RecordTime.ToString('yyyy-MM-dd HH:mm')). Check the edit history before retrying."
        try {
            $Res = Invoke-WebRequest @RecordParams -ErrorAction Stop
        }
        catch {
            throw [System.InvalidOperationException]::new($failureMessage, $_.Exception)
        }
        if (!(Test-AttendanceSubmission -StatusCode $Res.StatusCode -Content $Res.Content)) {
            throw $failureMessage
        }
        Write-Host "Succeed to send time record. $TimeRecordEvent $($Body.year)-$($Body.month)-$($Body.day) $($Body.time)"
    }
}

function Send-JobCanBeginningWork {
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]
        $AditGroupId
    )
    begin {
        Write-Host 'try to begin work.'
    }

    process {
        Restore-JobCanAuthentication
        Connect-JobCanCloudAttendance
        $Recordable = Test-CanRecord work_start
        if ($Recordable) {
            Send-TimeRecord -TimeRecordEvent work_start -AditGroupId $AditGroupId
        }
    }

    end {
        if ($Recordable) {
            Write-Host 'began work!! 😪'
        }
        else {
            Write-Host "Cannot record. It's already begun. 😅"
        }
    }
}

function Send-JobCanFinishingWork {
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]
        $AditGroupId
    )
    begin {
        Write-Host 'try to finish work.'
    }

    process {
        Restore-JobCanAuthentication
        Connect-JobCanCloudAttendance
        $Recordable = Test-CanRecord work_end
        if ($Recordable) {
            Send-TimeRecord -TimeRecordEvent work_end -AditGroupId $AditGroupId
        }
    }

    end {
        if ($Recordable) {
            Write-Host 'finished work!! 🍻'
        }
        else {
            Write-Host 'Cannot record. It was already over. 😅'
        }
    }
}

function Send-JobCanBeginningRest {
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]
        $AditGroupId
    )
    begin {
        Write-Host 'try to begin rest.'
    }

    process {
        Restore-JobCanAuthentication
        Connect-JobCanCloudAttendance
        $Recordable = Test-CanRecord rest_start
        if ($Recordable) {
            Send-TimeRecord -TimeRecordEvent rest_start -AditGroupId $AditGroupId
        }
    }

    end {
        if ($Recordable) {
            Write-Host 'began rest!! 😪'
        }
        else {
            Write-Host "Cannot record. It's already begun. 😅"
        }
    }
}

function Send-JobCanFinishingRest {
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]
        $AditGroupId
    )
    begin {
        Write-Host 'try to finish rest.'
    }

    process {
        Restore-JobCanAuthentication
        Connect-JobCanCloudAttendance
        $Recordable = Test-CanRecord rest_end
        if ($Recordable) {
            Send-TimeRecord -TimeRecordEvent rest_end -AditGroupId $AditGroupId
        }
    }

    end {
        if ($Recordable) {
            Write-Host 'finished rest!! 😭'
        }
        else {
            Write-Host 'Cannot record. It was already over. 😅'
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
        $AfterMidnight
    )
    begin {
        Write-Host 'start editing.'
        Restore-JobCanAuthentication
        Connect-JobCanCloudAttendance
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
        } | Edit-TimeRecord @Params
        $Completed = $true
    }

    end {
        if ($Completed) {
            Write-Host 'editing completed!! 👍'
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
        $Date
    )

    begin {
        Write-Host 'try to get attendances.'
        Restore-JobCanAuthentication
        Connect-JobCanCloudAttendance
        if (-not $Date) {
            $Date = Get-Date
        }
    }

    process {
        $Records = Get-AttendanceRecord -Date $Date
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
