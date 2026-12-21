param (
    [string] $ModuleManifestPath = (Join-Path $PSScriptRoot '../PSJobCanAttendance/PSJobCanAttendance.psd1')
)

BeforeAll {
    $module = Import-Module $ModuleManifestPath -Force -PassThru -ErrorAction Stop

    function Invoke-SessionScenario {
        param([string] $Scenario)

        & $module {
            param($Scenario, $Path)
            $originalPath = $script:JCCredentialPath
            $script:JCCredentialPath = Join-Path $Path 'credential'
            $script:MySession = $null
            $script:JCCredential = @{
                EmailOrStaffCode = 'first@example.invalid'
                Password = ConvertTo-SecureString 'test' -AsPlainText -Force
            }
            $trace = @{
                Sessions = [Collections.Generic.List[object]]::new()
                Passwords = 0
                Otp = 0
                Handoffs = 0
                Lists = 0
                Failure = ''
                Output = ''
            }
            $script:OtpProvider = { $trace.Otp++; '012345' }
            function Get-Date { [datetime]::new(2026, 1, 2, 12, 0, 0) }
            function Invoke-WebRequest($Method, $Uri, $Body, $WebSession) {
                $url = [uri]$Uri
                if ($url.Host -eq 'id.jobcan.jp' -and $Method -eq 'Get') {
                    $trace.Sessions.Add($WebSession)
                    return @{ Content = '<form id="new_user"><input name="user[password]"><input name="authenticity_token" value="first"></form>' }
                }
                if (![object]::ReferenceEquals($trace.Sessions[-1], $WebSession)) { throw 'Wrong session' }
                if ($url.Host -eq 'id.jobcan.jp') {
                    if ($Body.ContainsKey('user[password]')) {
                        $trace.Passwords++
                        return @{ Content = '<form id="edit_user"><input name="authenticity_token" value="second"><input id="user_otp_attempt"></form>' }
                    }
                    return @{ Content = 'アカウント情報' }
                }
                $response = @{ BaseResponse = @{ RequestMessage = @{ RequestUri = $url } }; StatusCode = 200 }
                switch ($url.AbsolutePath) {
                    '/jbcoauth/login' {
                        $trace.Handoffs++
                        if ($Scenario -eq 'failed') {
                            $response.BaseResponse.RequestMessage.RequestUri = [uri]'https://ssl.jobcan.jp/login/pc-employee-global'
                            return $response
                        }
                        $response.BaseResponse.RequestMessage.RequestUri = [uri]'https://ssl.jobcan.jp/employee'
                    }
                    '/employee/attendance' {
                        $trace.Lists++
                        if ($Scenario -eq 'expired' -and $trace.Lists -eq 2) {
                            $response.BaseResponse.RequestMessage.RequestUri = [uri]'https://ssl.jobcan.jp/login/pc-employee-global'
                            $response.Content = '<html>Sign in</html>'
                            return $response
                        }
                        $response.Content = '<table><tr><th>日付</th><th>出勤時刻</th><th>退勤時刻</th><th>勤怠状況</th></tr><tr><td><a href="?year=2026&month=1&day=2">01/02</a></td><td></td><td></td><td></td></tr></table>'
                    }
                    default { throw 'Unexpected attendance request' }
                }
                return $response
            }

            try {
                $ErrorActionPreference = 'Stop'
                & {
                    if ($Scenario -eq 'pipeline') {
                        @((Get-Date), (Get-Date)) | Get-JobCanAttendance
                    }
                    else {
                        Get-JobCanAttendance
                        if ($Scenario -eq 'clear') { Clear-JobCanAuthentication }
                        elseif ($Scenario -eq 'replace') {
                            Set-JobCanAuthentication -Credential ([pscredential]::new('second', $script:JCCredential.Password))
                        }
                        else { Get-JobCanAttendance }
                    }
                } 6>&1 | ForEach-Object { $trace.Output += $_.ToString() }
            }
            catch { $trace.Failure = $_.Exception.Message }
            finally {
                $trace.Cached = $script:MySession
                $script:MySession = $null
                $script:JCCredential = $null
                $script:OtpProvider = $null
                $script:JCCredentialPath = $originalPath
            }
            return $trace
        } $Scenario $TestDrive
    }
}

Describe 'Attendance sessions' {
    It 'reuses the authenticated session across independent commands' {
        $trace = Invoke-SessionScenario separate
        $trace.Failure | Should -BeNullOrEmpty
        $trace.Sessions.Count | Should -Be 1
        $trace.Passwords | Should -Be 1
        $trace.Otp | Should -Be 1
        $trace.Handoffs | Should -Be 1
        $trace.Lists | Should -Be 2
    }

    It 'signs in once for multiple dates in a pipeline' {
        $trace = Invoke-SessionScenario pipeline
        $trace.Failure | Should -BeNullOrEmpty
        $trace.Sessions.Count | Should -Be 1
        $trace.Otp | Should -Be 1
        $trace.Lists | Should -Be 2
    }

    It 'does not cache a session redirected to sign-in' {
        $trace = Invoke-SessionScenario failed
        $trace.Failure | Should -Be 'JobCan attendance sign-in failed.'
        $trace.Lists | Should -Be 0
        $trace.Cached | Should -BeNullOrEmpty
    }

    It 'discards the session on credential change (<action>)' -ForEach @(@{ action = 'clear' }, @{ action = 'replace' }) {
        $trace = Invoke-SessionScenario $action
        $trace.Failure | Should -BeNullOrEmpty
        $trace.Cached | Should -BeNullOrEmpty
    }
}

Describe 'Expired attendance sessions' {
    It 'keeps the expired session when the next command receives a sign-in page' {
        $trace = Invoke-SessionScenario expired
        $trace.Failure | Should -Not -BeNullOrEmpty
        $trace.Lists | Should -Be 2
        $trace.Sessions.Count | Should -Be 1
        [object]::ReferenceEquals($trace.Cached, $trace.Sessions[0]) | Should -BeTrue
    }
}
