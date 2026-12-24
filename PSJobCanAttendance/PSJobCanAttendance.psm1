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

function Get-HtmlForm {
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [string] $Content,

        [string] $Id,
        [switch] $CaseSensitive
    )

    # Without an ID the caller needs all inputs on the page, regardless of form.
    $form = $null
    if (!$Id) {
        $form = @{ Inputs = [Collections.Generic.List[string]]::new() }
    }
    foreach ($token in $script:HtmlFormTag.Matches($Content)) {
        $tag = $token.Groups['tag'].Value
        if ($tag -eq 'input' -and $form -and !$token.Groups['end'].Length) {
            $form.Inputs.Add($token.Value)
        }
        if (!$Id -or $tag -ne 'form') {
            continue
        }
        if ($token.Groups['end'].Length) {
            if ($form) {
                $form
                $form = $null
            }
            continue
        }
        if ($form) {
            throw "Unclosed HTML form: $Id."
        }
        $actual = Get-HtmlAttribute $token.Value id
        if ($actual -ceq $Id -or (!$CaseSensitive -and $actual -eq $Id)) {
            $form = @{ Tag = $token.Value; Inputs = [Collections.Generic.List[string]]::new() }
        }
    }
    if (!$Id) {
        return $form
    }
    if ($form) {
        throw "Unclosed HTML form: $Id."
    }
}

function Get-HtmlFieldValue {
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [string[]] $Inputs,

        [Parameter(Mandatory)]
        [string[]] $Names,

        [Parameter(Mandatory)]
        [string] $Description,

        [switch] $CaseSensitive
    )

    $fields = @{}
    foreach ($tag in $Inputs) {
        $name = Get-HtmlAttribute $tag name
        if ($name -cnotin $Names -and ($CaseSensitive -or $name -notin $Names)) {
            continue
        }
        if ($fields.ContainsKey($name)) {
            throw "Ambiguous $Description."
        }
        $fields[$name] = Get-HtmlAttribute $tag value
    }
    $Names | ForEach-Object {
        if ([string]::IsNullOrWhiteSpace($fields[$_])) {
            throw "Missing or empty $Description."
        }
    }
    return $fields
}

function Test-JobCanOtpPrompt {
    [OutputType([bool])]
    param(
        [AllowEmptyCollection()]
        [string[]] $Inputs
    )

    $otpInput = $Inputs | Where-Object {
        (Get-HtmlAttribute $_ id) -eq 'user_otp_attempt' -or
        (Get-HtmlAttribute $_ name) -eq 'user[otp_attempt]'
    } | Select-Object -First 1
    return [bool]$otpInput
}

function Find-AuthToken {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string] $Content,

        [Parameter(Mandatory)]
        [string] $Id
    )

    try {
        $forms = @(Get-HtmlForm -Content $Content -Id $Id)
    }
    catch {
        throw "Invalid CSRF form: $Id."
    }
    # JobCan reuses new_user for another form without a password field.
    if ($Id -eq 'new_user') {
        $forms = @($forms | Where-Object {
                $_.Inputs.Where({ (Get-HtmlAttribute $_ name) -eq 'user[password]' }, 'First').Count -gt 0
            })
    }
    if ($forms.Count -ne 1) {
        throw "Missing or ambiguous CSRF form: $Id."
    }
    $inputs = $forms[0].Inputs
    if ($Id -eq 'edit_user' -and !(Test-JobCanOtpPrompt -Inputs $inputs)) {
        throw 'OTP input and CSRF token must belong to the same form.'
    }
    $fields = Get-HtmlFieldValue -Inputs $inputs -Names authenticity_token -Description 'CSRF token'
    return $fields.authenticity_token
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
        if (Test-JobCanOtpPrompt -Inputs (Get-HtmlForm -Content $LoginPage).Inputs) {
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

        if ($LoginPage -notmatch 'アカウント情報' -or (Test-JobCanOtpPrompt -Inputs (Get-HtmlForm -Content $LoginPage).Inputs)) {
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

class AttendanceRecord {
    [datetime] $Date
    [string] $Start
    [string] $End
    [string] $Status
}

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

class AttendanceSheetRow {
    [Collections.Generic.List[string]] $Cells = [Collections.Generic.List[string]]::new()
    [bool] $HasHeading
}

function Get-AttendanceTable {
    [OutputType([Collections.Generic.List[AttendanceSheetRow]])]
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
                    $table = [Collections.Generic.List[AttendanceSheetRow]]::new()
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

class PunchHistoryRow {
    [string] $Event
    [string] $Time
    [string] $Status
    [string] $Actions
    [bool] $HasStrike
    [bool] $IsFullyStruck

    [bool] IsDeleted() {
        return !$this.Event -and $this.IsFullyStruck -and $this.Status -in '-', '削除済み'
    }
}

class HtmlRegion {
    [string] $Content
    [string] $Inner
    [System.Text.RegularExpressions.MatchCollection] $Tokens
    [int] $First
    [int] $Limit

    HtmlRegion([string] $source, [System.Text.RegularExpressions.MatchCollection] $sourceTokens, [int] $begin, [int] $end) {
        $this.Content = $source
        $this.Tokens = $sourceTokens
        $this.First = $begin
        $this.Limit = $end
        $opening = $sourceTokens[$begin - 1]
        $offset = $opening.Index + $opening.Length
        $this.Inner = $source.Substring($offset, $sourceTokens[$end].Index - $offset).Trim()
    }
}

$script:HtmlAttribute = [regex]::new('(?s)([\w:-]+)\s*=\s*(?:"(?<value>[^"]*)"|''(?<value>[^'']*)''|(?<value>[^\s>]+))')
& {
    # Consume quoted attributes as a unit, including adjacent attributes without whitespace.
    $tagTail = '(?=[\s/>])(?:(?>[^<>"'']+)|"[^"]*"|''[^'']*'')*>'
    # Bound individual regex searches on malformed input, not the total page processing time.
    $limit = [timespan]::FromSeconds(2)
    $tag = '(?is)<!--.*?-->|<(script|style)' + $tagTail + '.*?</\1\s*>|<(?<end>/?)(?<tag>[a-z][\w:-]*)' + $tagTail
    $script:HtmlTag = [regex]::new($tag, [Text.RegularExpressions.RegexOptions]::None, $limit)

    # NOTE: Keep only the structure and links needed by the monthly sheet.
    $keep = '(?<keep>(?:</?(?:table|tr|th|td|tfoot)|<a)' + $tagTail + ')'
    $script:SheetFilter = [regex]::new('(?is)' + $keep + '|' + $tag, [Text.RegularExpressions.RegexOptions]::None, $limit)

    # Skip runs of unrelated markup without treating quoted inputs as fields.
    $other = '(?:</?(?!(?:form|input|style|script)(?=[\s/>]))[a-z][\w:-]*' + $tagTail + '[^<]*)+'
    $script:HtmlFormTag = [regex]::new('(?is)' + $other + '|' + $tag, [Text.RegularExpressions.RegexOptions]::None, $limit)
}

function Get-HtmlAttribute {
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [ValidatePattern('\S')]
        [string]
        $Tag,

        [Parameter(Mandatory)]
        [ValidatePattern('^[\w:-]+\z')]
        [string]
        $Name
    )

    # JobCan can omit separators between attributes. Keep the first matching value.
    foreach ($attribute in $script:HtmlAttribute.Matches($Tag)) {
        if ($attribute.Groups[1].Value -eq $Name) {
            return [Net.WebUtility]::HtmlDecode($attribute.Groups['value'].Value)
        }
    }
}

function Find-HtmlRegion {
    [OutputType([HtmlRegion])]
    param(
        [Parameter(Mandatory)]
        [ValidatePattern('\S')]
        [string]
        $Content,

        [Parameter(Mandatory)]
        [ValidatePattern('^[a-z][\w:-]*\z')]
        [string]
        $Tag,

        [Parameter(Mandatory)]
        [ValidatePattern('^\S+\z')]
        [string]
        $Id,

        [switch]
        $RequireUnique
    )

    $tokens = $script:HtmlTag.Matches($Content)
    $first = $depth = $index = 0
    foreach ($token in $tokens) {
        $index++
        if ($token.Groups['tag'].Value -ne $Tag) {
            continue
        }
        if ($token.Groups['end'].Length) {
            if (!$depth) {
                continue
            }
            $depth--
            if ($depth) {
                continue
            }
            $last = $index - 1
            # Only a literal or entity-encoded ID can introduce another match.
            if (!$RequireUnique -or ($Content.IndexOf($Id, $token.Index, [StringComparison]::Ordinal) -lt 0 -and
                    $Content.IndexOf('&', $token.Index) -lt 0)) {
                break
            }
            continue
        }

        if ($depth) {
            $depth++
            if (!$RequireUnique) {
                continue
            }
        }
        if (!$token.Value.Contains($Id) -and !$token.Value.Contains('&')) {
            continue
        }
        if ((Get-HtmlAttribute -Tag $token.Value -Name id) -ceq $Id) {
            if ($first) {
                throw "Ambiguous HTML region: $Id."
            }
            $first = $index
            $depth = 1
        }
    }
    if (!$first -or $depth) {
        throw "Missing or incomplete HTML region: $Id."
    }
    return [HtmlRegion]::new($Content, $tokens, $first, $last)
}

function Get-HtmlTableTokenStream {
    [OutputType([System.Text.RegularExpressions.Match[]])]
    param(
        [Parameter(Mandatory)]
        [HtmlRegion]
        $Region
    )

    # Validate a single flat table before interpreting its cells.
    $stack = [Collections.Generic.Stack[string]]::new()
    $tokens = [Collections.Generic.List[System.Text.RegularExpressions.Match]]::new()
    $seen = $false
    $expectedCell = 'th'
    $parents = @{
        thead = 'table'
        tbody = 'table'
        tr = 'table', 'thead', 'tbody'
        th = 'tr'
        td = 'tr'
    }
    for ($i = $Region.First; $i -lt $Region.Limit; $i++) {
        $token = $Region.Tokens[$i]
        $name = $token.Groups['tag'].Value
        if ($name -eq 's') {
            $tokens.Add($token)
            continue
        }
        if ($name -notin 'table', 'thead', 'tbody', 'tr', 'th', 'td') {
            continue
        }
        if ($token.Groups['end'].Length) {
            if (!$stack.Count -or $stack.Pop() -ne $name) {
                throw 'Mismatched table tags.'
            }
            if ($name -eq 'tr') {
                $expectedCell = 'td'
            }
        }
        else {
            if ($name -eq 'table') {
                if ($seen) {
                    throw 'Unexpected second or nested table.'
                }
                $seen = $true
            }
            elseif (!$stack.Count -or $stack.Peek() -notin $parents[$name]) {
                throw "Unexpected table element: $name."
            }
            elseif ($name -in 'th', 'td' -and $name -ne $expectedCell) {
                throw 'Unexpected table cell.'
            }
            $stack.Push($name)
        }
        # Only row boundaries and cell markup are needed after validation.
        if ($name -in 'th', 'td' -or ($name -eq 'tr' -and $token.Groups['end'].Length)) {
            $tokens.Add($token)
        }
    }
    if ($stack.Count) {
        throw 'Missing or incomplete table rows.'
    }
    return , $tokens.ToArray()
}

function Read-HtmlTable {
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [HtmlRegion]
        $Region,

        [Parameter(Mandatory)]
        [ValidatePattern('\S')]
        [string[]]
        $Headers,
        [string] $MarkupColumn
    )

    $columns = @{}
    $rows = [Collections.Generic.List[hashtable]]::new()
    $row = @{}
    $index = $width = 0
    foreach ($token in (Get-HtmlTableTokenStream -Region $Region)) {
        $name = $token.Groups['tag'].Value
        if ($name -eq 's') {
            $hasStrike = $true
            continue
        }
        if (!$token.Groups['end'].Length) {
            $hasStrike = $false
            $offset = $token.Index + $token.Length
            continue
        }
        if ($name -eq 'tr') {
            if (!$width) {
                if ($columns.Count -ne $Headers.Count) {
                    throw 'Missing table headings.'
                }
                $width = $index
            }
            elseif ($width -ne $index) {
                throw 'Unexpected table column count.'
            }
            else {
                $rows.Add($row)
            }
            $index = 0
            $row = @{}
            continue
        }

        # Count every column, but only decode cells that the caller requested.
        $column = $index
        $index++
        if ($width -and !$columns.ContainsKey($column)) {
            continue
        }
        $raw = $Region.Content.Substring($offset, $token.Index - $offset)
        $text = [Net.WebUtility]::HtmlDecode($script:HtmlTag.Replace($raw, '')).Trim()
        if (!$width) {
            $label = $text -replace '\s', ''
            if ($label -in $Headers) {
                if ($columns.ContainsValue($label)) {
                    throw 'Duplicate table heading.'
                }
                $columns[$column] = $label
            }
        }
        else {
            $row[$columns[$column]] = @{
                Text = $text
                HasStrike = $hasStrike
                IsFullyStruck = $hasStrike -and $raw -match '^\s*<s>[^<>&]+</s>\s*(?:<br\s*/?>)?\s*$'
            }
            if ($columns[$column] -eq $MarkupColumn) {
                $row[$MarkupColumn].Markup = $raw
            }
        }
    }
    if (!$rows.Count) {
        throw 'Missing or incomplete table rows.'
    }
    return $rows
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
    $records = [Collections.Generic.List[PunchHistoryRow]]::new()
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
        Assert-UniquePunchForm -Rows $records.ToArray()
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

function Send-JobCanBeginningWork {
    [CmdletBinding()]
    param (
        [Parameter()]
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
        [Parameter()]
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

function Edit-JobCanAttendance {
    [CmdletBinding()]
    param (
        [Parameter(Mandatory,
            ValueFromPipelineByPropertyName)]
        [ValidateSet('work_start', 'work_end', 'rest_start', 'rest_end')]
        $TimeRecordEvent,
        [Parameter()]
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

function Remove-JobCanAttendance {
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param(
        [Parameter(Mandatory, ValueFromPipelineByPropertyName)]
        [ValidateSet('work_start', 'work_end', 'rest_start', 'rest_end')]
        [string] $TimeRecordEvent,
        [Parameter(Mandatory, Position = 0, ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [ValidateNotNullOrEmpty()]
        [datetime[]] $RecordTime,
        [Parameter(ValueFromPipelineByPropertyName)]
        [switch] $AfterMidnight,
        [switch] $Quiet
    )

    begin {
        Write-JobCanMessage 'start removing time records.' -Quiet:$Quiet
        if ($WhatIfPreference -and !$script:JCCredential -and !(Test-Path -LiteralPath $script:JCCredentialPath)) {
            throw 'Set JobCan credentials with Set-JobCanAuthentication before using -WhatIf.'
        }
        Restore-JobCanAuthentication
        $allowReauthentication = $null -ne $script:MySession
        Connect-JobCanCloudAttendance -Quiet:$Quiet
        $events = @{ work_start = '出勤'; work_end = '退勤'; rest_start = '休憩開始'; rest_end = '休憩終了' }
        $batch = @{ Completed = $false; Skipped = $false }
    }
    process {
        $RecordTime | ForEach-Object {
            $stamp = ConvertTo-AttendanceEditDateTime -RecordTime $_ -AfterMidnight:$AfterMidnight
            $date = [datetime]::new($stamp.Year, $stamp.Month, $stamp.Day)
            $time = $stamp.Time.Insert(2, ':')
            $target = '{0} {1} {2}' -f $TimeRecordEvent, $date.ToString('yyyy-MM-dd', [cultureinfo]::InvariantCulture), $time
            $uri = 'https://ssl.jobcan.jp/employee/adit/modify/?year={0}&month={1}&day={2}' -f $stamp.Year, $stamp.Month, $stamp.Day
            $content = Get-AttendancePage -Uri $uri -AllowReauthentication:$allowReauthentication -Quiet:$Quiet
            $allowReauthentication = $false
            try {
                $body = Get-RemovalRequestBody -Content $content -Date $date -Time $time -Event $events[$TimeRecordEvent]
            }
            catch {
                throw "Cannot identify a single removable time record. $target"
            }
            if (!$PSCmdlet.ShouldProcess($target, 'Remove time record')) {
                $batch.Skipped = $true
                return
            }

            $request = @{
                Method = 'Post'
                Uri = 'https://ssl.jobcan.jp/employee/adit/delete/'
                WebSession = $script:MySession
                MaximumRedirection = 0
                Body = $body
            }
            $failure = "Could not confirm removal of $target. Check history before retrying."
            $result = Invoke-AttendanceSubmission -Request $request -FailureMessage $failure -PassThru
            try {
                $confirmed = Test-RemovalResult -Result $result -Body $body -Time $time
            }
            catch {
                throw $failure
            }
            if (!$confirmed) {
                throw $failure
            }
            Write-JobCanMessage "Succeed to remove time record. $target" -Quiet:$Quiet
            $batch.Completed = $true
        }
    }
    end {
        if ($batch.Completed -and !$batch.Skipped) {
            Write-JobCanMessage 'removal completed!! 👍' -Quiet:$Quiet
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
