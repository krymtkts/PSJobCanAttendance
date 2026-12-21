param (
    [string] $ModuleManifestPath = (Join-Path $PSScriptRoot '../PSJobCanAttendance/PSJobCanAttendance.psd1')
)

BeforeAll {
    $module = Import-Module $ModuleManifestPath -Force -PassThru -ErrorAction Stop

    function Invoke-TestLogin {
        param(
            [string] $First = '<form id="new_user"><input name="authenticity_token" value="first-token"></form>',
            [string] $Second = '<form id="edit_user"><input name="authenticity_token" value="second-token"><input id="user_otp_attempt" name="user[otp_attempt]"></form>',
            [string] $Last = 'アカウント情報',
            [switch] $Interactive,
            [string] $OuterToken
        )

        & $module {
            param($First, $Second, $Last, $Interactive, $token)
            $session = [object]::new()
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
            function Invoke-WebRequest($Uri, $Method, $Body, $WebSession, $SessionVariable) {
                if ($SessionVariable -eq 'script:MySession' -and $Method -eq 'Get') {
                    $script:MySession = $session
                    return @{ Content = $First }
                }
                if (![object]::ReferenceEquals($session, $WebSession)) { throw 'Session changed' }
                if ($Uri -eq 'https://ssl.jobcan.jp/jbcoauth/login' -and $Method -eq 'Get') {
                    $trace.OAuth++
                    return @{ Content = 'OK' }
                }
                if ($Uri -ne 'https://id.jobcan.jp/users/sign_in' -or $Method -ne 'Post') {
                    throw 'Unexpected request'
                }
                $trace.Posts.Add($Body)
                if ($Body.ContainsKey('user[password]')) { return @{ Content = $Second } }
                if ($Last -eq 'offline') { throw 'offline' }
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
    It 'uses the login token but omits the OTP form token' {
        $login = Invoke-TestLogin
        $login.Failure | Should -BeNullOrEmpty
        $login.Posts.Count | Should -Be 2
        $login.Posts[0].authenticity_token | Should -BeExactly 'first-token'
        $login.Posts[1].authenticity_token | Should -BeNullOrEmpty
        $login.Provider | Should -Be 1
        $login.Prompt | Should -Be 0
        $login.OAuth | Should -Be 1
    }

    It 'uses a caller variable when prompting for an OTP' {
        $login = Invoke-TestLogin -Interactive -OuterToken 'unrelated'
        $login.Failure | Should -BeNullOrEmpty
        $login.Posts[1].authenticity_token | Should -BeExactly 'unrelated'
        $login.Posts[1]['user[otp_attempt]'] | Should -BeExactly '012345'
        $login.Provider | Should -Be 0
        $login.Prompt | Should -Be 1
    }

    It 'fails when sign-in succeeds without an OTP form' {
        $login = Invoke-TestLogin -Second 'アカウント情報'
        $login.Failure | Should -Not -BeNullOrEmpty
        $login.Posts.Count | Should -Be 1
        $login.Provider | Should -Be 0
        $login.Prompt | Should -Be 0
        $login.OAuth | Should -Be 0
    }
}
