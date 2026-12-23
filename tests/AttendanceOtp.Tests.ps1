param (
    [string] $ModuleManifestPath = (Join-Path $PSScriptRoot '../PSJobCanAttendance/PSJobCanAttendance.psd1')
)

BeforeAll {
    $module = Import-Module $ModuleManifestPath -Force -PassThru -ErrorAction Stop

    function Invoke-TestLogin {
        param(
            [string] $First = '<form id="new_user"><input name="user[password]"><input name="authenticity_token" value="first-token"></form>',
            [string] $Second = '<form id="edit_user"><input name="authenticity_token" value="second-token"><input id="user_otp_attempt" name="user[otp_attempt]"></form>',
            [string] $Last = 'アカウント情報',
            [switch] $Interactive,
            [string] $OuterToken
        )

        & $module {
            param($First, $Second, $Last, $Interactive, $token)
            $trace = @{
                Posts = [Collections.Generic.List[object]]::new()
                Provider = 0
                Prompt = 0
                OAuth = 0
                Failure = ''
                Output = ''
            }
            function Read-Host($Prompt) {
                $trace.Prompt++
                '012345'
            }
            function Invoke-WebRequest($Uri, $Method, $Body, $WebSession) {
                if ($Uri -eq 'https://id.jobcan.jp/users/sign_in' -and $Method -eq 'Get') {
                    if ($First -eq 'offline') { throw 'offline: first-token' }
                    $trace.Session = $WebSession
                    return @{ Content = $First }
                }
                if (![object]::ReferenceEquals($trace.Session, $WebSession)) { throw 'Session changed' }
                if ($Uri -eq 'https://ssl.jobcan.jp/jbcoauth/login' -and $Method -eq 'Get') {
                    $trace.OAuth++
                    if ($Last -eq 'oauth failure') { throw 'offline: second-token' }
                    return @{ BaseResponse = @{ ResponseUri = [uri]'https://ssl.jobcan.jp/employee' } }
                }
                if ($Uri -ne 'https://id.jobcan.jp/users/sign_in' -or $Method -ne 'Post') {
                    throw 'Unexpected request'
                }
                $trace.Posts.Add($Body)
                if ($Body.ContainsKey('user[password]')) {
                    if ($Second -eq 'offline') { throw 'offline: first-token dummy-password' }
                    return @{ Content = $Second }
                }
                if ($Last -eq 'offline') { throw 'offline: second-token 012345' }
                if ($Last -eq 'oauth failure') { return @{ Content = 'アカウント情報' } }
                return @{ Content = $Last }
            }

            $script:JCCredential = @{
                EmailOrStaffCode = 'test@example.invalid'
                Password = ConvertTo-SecureString 'dummy-password' -AsPlainText -Force
            }
            if (!$Interactive) {
                $script:OtpProvider = { $trace.Provider++; '012345' }
            }
            try {
                Connect-JobCanCloudAttendance -Verbose -ErrorAction Stop 4>&1 6>&1 |
                    ForEach-Object { $trace.Output += $_.ToString() }
            }
            catch {
                $trace.Failure = $_.Exception.Message
            }
            finally {
                $script:JCCredential = $null
                $script:OtpProvider = $null
                $script:MySession = $null
            }
            return $trace
        } $First $Second $Last $Interactive $OuterToken
    }
}

Describe 'JobCan sign-in' {
    It 'reads sign-in and OTP fields after quoted delimiters' {
        $first = '<form title="a > b" id="NEW_USER"><input name="USER[PASSWORD]"><input name="AUTHENTICITY_TOKEN"value="first&amp;value"></form>'
        $second = '<form id="EDIT_USER"><input title="a > b" name="USER[OTP_ATTEMPT]"><input title=">" name="authenticity_token" value="second"></form>'
        $login = Invoke-TestLogin -First $first -Second $second
        $login.Failure | Should -BeNullOrEmpty
        $login.Posts[0].authenticity_token | Should -BeExactly 'first&value'
        $login.Posts[1].authenticity_token | Should -BeExactly 'second'
        $login.OAuth | Should -Be 1
    }

    It 'does not prompt for a pseudo OTP input inside an attribute' {
        $login = Invoke-TestLogin -Second 'アカウント情報<div title=''<input id="user_otp_attempt">''></div>'
        $login.Failure | Should -BeNullOrEmpty
        $login.Provider | Should -Be 0
        $login.OAuth | Should -Be 1
    }

    It 'never borrows the token of a nested sign-in form' {
        $login = Invoke-TestLogin -First '<form id="new_user"><input name="user[password]"><form><input name="authenticity_token" value="wrong"></form>'
        $login.Failure | Should -Match 'CSRF'
        $login.Posts.Count | Should -Be 0
    }

    It 'selects the password form when another sign-in form shares its ID' {
        $password = '<form id="new_user"><input name="authenticity_token" value="password-token"><input name="user[password]" type="password"></form>'
        $alternate = '<form id="new_user"><input name="authenticity_token" value="other-token"></form>'
        $google = '<form id="new_user_google" class="new_user"><input name="authenticity_token" value="google-token"></form>'
        ($password + $google + $alternate), ($alternate + $google + $password) | ForEach-Object {
            $login = Invoke-TestLogin -First $_
            $login.Failure | Should -BeNullOrEmpty
            $login.Posts[0].authenticity_token | Should -BeExactly 'password-token'
            $login.Posts[1].authenticity_token | Should -BeExactly 'second-token'
            $login.OAuth | Should -Be 1
        }
    }

    It 'never posts credentials when no password form can be identified' {
        $login = Invoke-TestLogin -First '<form id="new_user"><input name="authenticity_token" value="other-token"></form>'
        $login.Failure | Should -Match 'CSRF form'
        $login.Posts.Count | Should -Be 0
    }

    It 'submits each form token in the same session without logging credentials' {
        $login = Invoke-TestLogin
        $login.Failure | Should -BeNullOrEmpty
        $login.Posts.Count | Should -Be 2
        $login.Posts[0].authenticity_token | Should -BeExactly 'first-token'
        $login.Posts[1].authenticity_token | Should -BeExactly 'second-token'
        $login.Posts[1]['user[otp_attempt]'] | Should -BeOfType ([string])
        $login.Posts[1]['user[otp_attempt]'] | Should -BeExactly '012345'
        $login.Output | Should -Not -Match 'first-token|second-token|dummy-password|012345'
        $login.Provider | Should -Be 1
        $login.Prompt | Should -Be 0
        $login.OAuth | Should -Be 1
    }

    It 'ignores a caller variable when prompting for an OTP' {
        $login = Invoke-TestLogin -Interactive -OuterToken 'unrelated'
        $login.Failure | Should -BeNullOrEmpty
        $login.Posts[1].authenticity_token | Should -BeExactly 'second-token'
        $login.Posts[1]['user[otp_attempt]'] | Should -BeExactly '012345'
        $login.Provider | Should -Be 0
        $login.Prompt | Should -Be 1
    }

    It 'continues when sign-in succeeds without an OTP form' {
        $login = Invoke-TestLogin -Second 'アカウント情報'
        $login.Failure | Should -BeNullOrEmpty
        $login.Posts.Count | Should -Be 1
        $login.Provider | Should -Be 0
        $login.Prompt | Should -Be 0
        $login.OAuth | Should -Be 1
    }

    It 'uses the supplied HTML, not a caller response or a neighboring form' {
        & $module {
            $res = @{ Content = '<form id="new_user"><input name="authenticity_token" value="outer"></form>' }
            $html = @"
<form id="other"><input name="authenticity_token" value="wrong"></form>
<form class="login" id='new_user'><input name='user[password]'>
    <input value='a&amp;b==' type="hidden"
        name='authenticity_token'>
</form>
"@
            Find-AuthToken -Content $html -Id new_user | Should -BeExactly 'a&b=='
        }
    }

    It 'recognizes the OTP input by name with different attribute order and quoting' {
        $html = @"
<form id='edit_user'>
  <input name='user[otp_attempt]' type='text'>
  <input value='otp-token==' name='authenticity_token'>
</form>
"@
        $login = Invoke-TestLogin -Second $html
        $login.Failure | Should -BeNullOrEmpty
        $login.Posts[1].authenticity_token | Should -BeExactly 'otp-token=='
    }

    It 'ignores a reference to the OTP field outside an input' {
        $login = Invoke-TestLogin -Second 'アカウント情報 <!-- <input id="user_otp_attempt"> --><script>var id = "user_otp_attempt";</script>'
        $login.Failure | Should -BeNullOrEmpty
        $login.Posts.Count | Should -Be 1
        $login.OAuth | Should -Be 1
    }

    It 'stops before sending credentials for <Case>' -ForEach @(
        @{ Case = 'missing token'; Fields = '' }
        @{ Case = 'empty token'; Fields = '<input name="authenticity_token" value=" ">' }
        @{ Case = 'duplicate tokens'; Fields = '<input name="authenticity_token" value="a"><input name="authenticity_token" value="b">' }
        @{ Case = 'token in another form'; Fields = '</form><form id="other"><input name="authenticity_token" value="wrong">' }
        @{ Case = 'duplicate forms'; Fields = '<input name="authenticity_token" value="a"></form><form id="ID"><input name="authenticity_token" value="b">' }
    ) {
        $first = '<form id="new_user"><input name="user[password]">' + $Fields.Replace('<form id="ID">', '<form id="new_user"><input name="user[password]">') + '</form>'
        $second = '<form id="edit_user"><input id="user_otp_attempt">' + $Fields.Replace('<form id="ID">', '<form id="edit_user"><input id="user_otp_attempt">') + '</form>'
        $password = Invoke-TestLogin -First $first
        $otp = Invoke-TestLogin -Second $second
        $password.Posts.Count | Should -Be 0
        $otp.Posts.Count | Should -Be 1
        $password, $otp | ForEach-Object {
            $_.Failure | Should -Match 'CSRF'
            $_.Provider | Should -Be 0
            $_.Prompt | Should -Be 0
            $_.OAuth | Should -Be 0
        }
    }

    It 'rejects an account response that still contains a real OTP prompt' {
        $login = Invoke-TestLogin -Last 'アカウント情報<input id="user_otp_attempt">'
        $login.Failure | Should -Match 'Login failed'
        $login.Posts.Count | Should -Be 2
        $login.OAuth | Should -Be 0
    }

    It 'does not request an OTP after password rejection' {
        $login = Invoke-TestLogin -Second '<form id="new_user">Rejected</form>'
        $login.Failure | Should -Match 'Login failed'
        $login.Provider | Should -Be 0
        $login.Prompt | Should -Be 0
        $login.Posts.Count | Should -Be 1
        $login.OAuth | Should -Be 0
    }

    It 'rejects an OTP field outside the token form' {
        $login = Invoke-TestLogin -Second '<input id="user_otp_attempt"><form id="edit_user"><input name="authenticity_token" value="other"></form>'
        $login.Failure | Should -Match 'same form'
        $login.Provider | Should -Be 0
        $login.Posts.Count | Should -Be 1
        $login.OAuth | Should -Be 0
    }

    It 'does not echo request details when <Stage> fails' -ForEach @(
        @{ Stage = 'First'; Count = 0 }
        @{ Stage = 'Second'; Count = 1 }
    ) {
        $params = @{ $Stage = 'offline' }
        $login = Invoke-TestLogin @params
        $login.Failure | Should -Match 'request failed'
        ($login.Output + $login.Failure) | Should -Not -Match 'first-token|dummy-password'
        $login.Posts.Count | Should -Be $Count
        $login.Provider | Should -Be 0
        $login.OAuth | Should -Be 0
    }

    It 'does not echo the response when the attendance handoff fails' {
        $login = Invoke-TestLogin -Last 'oauth failure'
        $login.Failure | Should -Match 'attendance request failed'
        ($login.Output + $login.Failure) | Should -Not -Match 'second-token'
        $login.OAuth | Should -Be 1
    }

    It 'never retries after <Case>' -ForEach @(
        @{ Case = 'OTP rejection'; Reply = 'Rejected' }
        @{ Case = 'another OTP prompt'; Reply = 'アカウント情報<form id="edit_user"><input id="user_otp_attempt"></form>' }
        @{ Case = 'transport failure'; Reply = 'offline' }
    ) {
        $login = Invoke-TestLogin -Last $Reply
        $login.Failure | Should -Not -BeNullOrEmpty
        ($login.Output + $login.Failure) | Should -Not -Match 'first-token|second-token|dummy-password|012345'
        $login.Posts.Count | Should -Be 2
        $login.Provider | Should -Be 1
        $login.OAuth | Should -Be 0
    }
}
