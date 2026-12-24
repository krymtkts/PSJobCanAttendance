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
