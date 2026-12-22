param (
    [string] $ModuleManifestPath = (Join-Path $PSScriptRoot '../PSJobCanAttendance/PSJobCanAttendance.psd1')
)

BeforeAll {
    $module = Import-Module $ModuleManifestPath -Force -PassThru -ErrorAction Stop

    function Invoke-SessionScenario {
        param([string] $Scenario, [hashtable] $Options = @{})

        & $module {
            param($Scenario, $Path, $Options)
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
                Reads = [Collections.Generic.List[string]]::new()
                Posts = 0
                Failure = ''
                Output = ''
                Diagnostics = @()
                Messages = @()
                Records = @()
            }
            $script:OtpProvider = { $trace.Otp++; '012345' }
            function Get-Date { [datetime]::new(2026, 1, 2, 12, 0, 0) }
            function Invoke-WebRequest {
                [CmdletBinding()]
                param([string] $Method, [uri] $Uri, [hashtable] $Body, [Microsoft.PowerShell.Commands.WebRequestSession] $WebSession)
                Write-Verbose 'private-transport-data'
                $url = [uri]$Uri
                if ($url.Host -eq 'id.jobcan.jp' -and $Method -eq 'Get') {
                    $trace.Sessions.Add($WebSession)
                    if ($trace.Sessions.Count -gt 2) {
                        throw 'Too many sign-ins'
                    }
                    return @{ StatusCode = 200; Content = '<form id="new_user"><input name="user[password]"><input name="authenticity_token" value="first"></form>' }
                }
                if (![object]::ReferenceEquals($trace.Sessions[-1], $WebSession)) { throw 'Wrong session' }
                if ($url.Host -eq 'id.jobcan.jp') {
                    if ($Body.ContainsKey('user[password]')) {
                        $trace.Passwords++
                        if ($Scenario -eq 'noOtp' -and $trace.Passwords -eq 2) {
                            return @{ StatusCode = 200; Content = 'アカウント情報' }
                        }
                        return @{ StatusCode = 200; Content = '<form id="edit_user"><input name="authenticity_token" value="second"><input id="user_otp_attempt"></form>' }
                    }
                    return @{ StatusCode = 200; Content = 'アカウント情報' }
                }
                $response = @{ BaseResponse = [pscustomobject]@{ RequestMessage = @{ RequestUri = $url } }; StatusCode = 200 }
                if ($Method -eq 'Post') {
                    $trace.Posts++
                    if ($Body.token -ne "token-$($trace.Sessions.Count)") {
                        throw 'Stale form'
                    }
                    if ($Scenario -eq 'postLogin') {
                        return @{ StatusCode = 200; Content = '<html>Sign in</html>' }
                    }
                    return @{ StatusCode = 200; Content = '{"result":1}' }
                }
                if ($url.AbsolutePath -ne '/jbcoauth/login') {
                    $trace.Reads.Add($url.PathAndQuery)
                    $n = $trace.Reads.Count
                    if ($n -eq 2 -and $Scenario -eq 'offline') {
                        throw 'Offline'
                    }
                    if ($n -eq 2 -and $Scenario -eq 'other') {
                        $response.BaseResponse.RequestMessage.RequestUri = [uri]'https://example.invalid/login/pc-employee-global'
                    }
                    if ($n -eq 2 -and $Scenario -eq 'missingUri') {
                        $response.BaseResponse = @{ ResponseUri = $null }
                    }
                    if (($n -eq 1 -and $Scenario -eq 'fresh') -or
                        ($n -eq 2 -and $Scenario -in 'expired', 'noOtp', 'punch', 'break', 'blocked', 'edit', 'failedRetry', 'legacy') -or
                        ($n -eq 3 -and $Scenario -in 'lateList', 'lateForm', 'lateEdit') -or
                        ($n -ge 2 -and $Scenario -eq 'repeated')) {
                        $login = [uri]'https://ssl.jobcan.jp/login/pc-employee-global'
                        $response.BaseResponse = if ($Scenario -eq 'legacy') {
                            @{ ResponseUri = $login }
                        }
                        else {
                            [pscustomobject]@{ RequestMessage = @{ RequestUri = $login } }
                        }
                        $response.Content = '<html>Sign in</html>'
                        return $response
                    }
                }
                switch ($url.AbsolutePath) {
                    '/jbcoauth/login' {
                        $trace.Handoffs++
                        if ($Scenario -eq 'failed' -or ($Scenario -eq 'failedRetry' -and $trace.Handoffs -eq 2)) {
                            $response.BaseResponse.RequestMessage.RequestUri = [uri]'https://ssl.jobcan.jp/login/pc-employee-global'
                            return $response
                        }
                        $response.BaseResponse.RequestMessage.RequestUri = [uri]'https://ssl.jobcan.jp/employee'
                    }
                    '/employee/attendance' {
                        $trace.Lists++
                        $response.Content = '<table><tr><th>日付</th><th>出勤時刻</th><th>退勤時刻</th><th>勤怠状況</th></tr><tr><td><a href="?year=2026&month=1&day=2">01/02</a></td><td></td><td></td><td></td></tr></table>'
                    }
                    { $url.AbsolutePath -eq '/employee/adit/modify/' -and $url.Query } {
                        $trace.Lists++
                        $response.Content = '<form method="POST" action="/employee/adit/insert" id="modifyForm">' +
                            '<input name="year" value="2026"><input name="month" value="1"><input name="day" value="2"></form>'
                        if ($Scenario -in 'blocked', 'break' -or ($Scenario -eq 'denied' -and $trace.Lists -eq 1) -or
                            ($Scenario -eq 'commands' -and $trace.Posts -gt 0)) {
                            $response.Content += '<div id="logs-table"><table><thead><tr><th>打刻区分</th><th>時刻</th><th>修正・削除・取下げ</th></tr></thead>' +
                                '<tbody><tr><td>出勤</td><td>08:00</td><td>-</td></tr>'
                            if ($Scenario -eq 'commands' -and $trace.Posts -ge 2) {
                                $response.Content += '<tr><td>休憩開始</td><td>11:45</td><td>-</td></tr>'
                            }
                            if ($Scenario -eq 'commands' -and $trace.Posts -ge 3) {
                                $response.Content += '<tr><td>休憩終了</td><td>11:55</td><td>-</td></tr>'
                            }
                            $response.Content += '</tbody></table></div>'
                        }
                        else {
                            $response.Content += '<div id="logs-table"><div class="jbc-text-muted">打刻一覧</div></div>'
                        }
                    }
                    { !$url.Query -and $_ -in '/employee', '/employee/adit/modify/' } {
                        $response.Content = @(
                            '<input name="token" type="hidden" value="token-{0}">' -f $trace.Sessions.Count
                            '<input name="client_id" type="hidden" value="1">'
                            '<input name="employee_id" type="hidden" value="2">'
                        ) -join [Environment]::NewLine
                        if ($url.AbsolutePath -eq '/employee/adit/modify/') {
                            $response.Content = '<form id="modifyForm" method="POST" action="/employee/adit/insert">' + $response.Content + '</form>'
                        }
                    }
                    default { throw 'Unexpected attendance request' }
                }
                return $response
            }

            try {
                $ErrorActionPreference = 'Stop'
                & {
                    if ($Scenario -eq 'commands') {
                        Get-JobCanAttendance @Options
                        Send-JobCanBeginningWork -AditGroupId 1 @Options
                        Send-JobCanBeginningRest -AditGroupId 1 @Options
                        Send-JobCanFinishingRest -AditGroupId 1 @Options
                        Send-JobCanFinishingWork -AditGroupId 1 @Options
                        (Get-Date) | Edit-JobCanAttendance -TimeRecordEvent work_end -AditGroupId 1 @Options
                    }
                    elseif ($Scenario -eq 'denied') {
                        Send-JobCanBeginningWork -AditGroupId 1 @Options
                        Send-JobCanBeginningRest -AditGroupId 1 @Options
                        Send-JobCanFinishingRest -AditGroupId 1 @Options
                        Send-JobCanFinishingWork -AditGroupId 1 @Options
                    }
                    elseif ($Scenario -eq 'defaults') {
                        Get-JobCanAttendance -Quiet
                        Get-JobCanAttendance
                    }
                    elseif ($Scenario -eq 'verbose') {
                        Get-JobCanAttendance -Verbose
                        Send-JobCanBeginningWork -AditGroupId 1 -Verbose
                        Edit-JobCanAttendance -RecordTime (Get-Date) -TimeRecordEvent work_end -AditGroupId 1 -Notice 'private-note' -Verbose
                    }
                    elseif ($Scenario -eq 'pipeline') {
                        @((Get-Date), (Get-Date)) | Get-JobCanAttendance @Options
                    }
                    else {
                        Get-JobCanAttendance @Options
                        if ($Scenario -eq 'clear') { Clear-JobCanAuthentication }
                        elseif ($Scenario -eq 'replace') {
                            Set-JobCanAuthentication -Credential ([pscredential]::new('second', $script:JCCredential.Password))
                        }
                        elseif ($Scenario -eq 'break') {
                            Send-JobCanBeginningRest -AditGroupId 1 @Options
                        }
                        elseif ($Scenario -in 'punch', 'blocked', 'lateForm', 'postLogin') {
                            Send-JobCanBeginningWork -AditGroupId 1 @Options
                        }
                        elseif ($Scenario -in 'edit', 'lateEdit') {
                            $dates = @((Get-Date), (Get-Date).AddDays(1))
                            if ($Scenario -eq 'lateEdit') {
                                $dates | Edit-JobCanAttendance -TimeRecordEvent work_start -AditGroupId 1 @Options
                            }
                            else {
                                Edit-JobCanAttendance -RecordTime $dates -TimeRecordEvent work_start -AditGroupId 1 @Options
                            }
                        }
                        elseif ($Scenario -eq 'lateList') {
                            @((Get-Date), (Get-Date)) | Get-JobCanAttendance @Options
                        }
                        else {
                            Get-JobCanAttendance @Options
                            if ($Scenario -eq 'expired') {
                                Get-JobCanAttendance @Options
                            }
                        }
                    }
                } 4>&1 6>&1 | ForEach-Object {
                    if ($_ -is [System.Management.Automation.VerboseRecord]) {
                        $trace.Diagnostics += $_.Message
                    }
                    elseif ($_ -is [System.Management.Automation.InformationRecord]) {
                        $trace.Messages += $_.ToString()
                    }
                    else {
                        $trace.Records += $_
                    }
                    $trace.Output += $_.ToString()
                }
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
        } $Scenario $TestDrive $Options
    }
}

Describe 'Attendance sessions' {
    It 'reuses a session for reads, punches and edits without empty verbose messages' {
        $trace = Invoke-SessionScenario verbose
        $trace.Failure | Should -BeNullOrEmpty
        $trace.Sessions.Count | Should -Be 1
        $trace.Lists | Should -Be 2
        $trace.Posts | Should -Be 2
        $trace.Messages[0] | Should -BeExactly 'try to get attendances.'
        $trace.Messages[-1] | Should -BeExactly 'editing completed!! 👍'
        $trace.Output | Should -Not -Match 'private-note|private-transport-data|token-1|CookieContainer|first@example|012345|employee_id|client_id'
        $trace.Diagnostics | Should -Be @(
            'Sign-in GET HTTP 200'
            'Sign-in POST HTTP 200'
            'Sign-in POST HTTP 200'
            'Attendance sign-in GET HTTP 200'
            'Attendance GET HTTP 200'
            'Attendance GET HTTP 200'
            'Attendance GET HTTP 200'
            'Attendance POST HTTP 200'
            'Attendance GET HTTP 200'
            'Attendance POST HTTP 200'
        )
    }

    It 'keeps the OTP provider code out of diagnostics and respects WhatIf' {
        & $module {
            $original = $script:OtpProvider
            try {
                $messages = Set-JobCanOtpProvider { 'private-provider' } -Verbose 4>&1
                ($messages | Out-String) | Should -Not -Match 'private-provider'
                Set-JobCanOtpProvider { 'other-provider' } -WhatIf
                $script:OtpProvider.Invoke()[0] | Should -BeExactly 'private-provider'
            }
            finally {
                $script:OtpProvider = $original
            }
        }
    }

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
    It 'retries the same read once with a new session: <Scenario>' -ForEach @(
        @{ Scenario = 'expired'; Posts = 0 }
        @{ Scenario = 'legacy'; Posts = 0 }
        @{ Scenario = 'noOtp'; Posts = 0 }
        @{ Scenario = 'punch'; Posts = 1 }
        @{ Scenario = 'break'; Posts = 1 }
        @{ Scenario = 'blocked'; Posts = 0 }
        @{ Scenario = 'edit'; Posts = 2 }
    ) {
        $trace = Invoke-SessionScenario $Scenario
        $trace.Failure | Should -BeNullOrEmpty
        $trace.Sessions.Count | Should -Be 2
        $trace.Passwords | Should -Be 2
        $trace.Otp | Should -Be (1 + [int]($Scenario -ne 'noOtp'))
        $trace.Reads[2] | Should -BeExactly $trace.Reads[1]
        $trace.Posts | Should -Be $Posts
        [object]::ReferenceEquals($trace.Cached, $trace.Sessions[0]) | Should -BeFalse
        [object]::ReferenceEquals($trace.Cached, $trace.Sessions[1]) | Should -BeTrue
        if ($Scenario -eq 'expired') {
            $trace.Reads.Count | Should -Be 4
            $trace.Lists | Should -Be 3
        }
    }

    It 'stops without restarting the command: <Scenario>' -ForEach @(
        @{ Scenario = 'fresh'; Logins = 1; Reads = 1; Posts = 0 }
        @{ Scenario = 'repeated'; Logins = 2; Reads = 3; Posts = 0 }
        @{ Scenario = 'failedRetry'; Logins = 2; Reads = 2; Posts = 0 }
        @{ Scenario = 'lateList'; Logins = 1; Reads = 3; Posts = 0 }
        @{ Scenario = 'lateForm'; Logins = 1; Reads = 3; Posts = 0 }
        @{ Scenario = 'lateEdit'; Logins = 1; Reads = 3; Posts = 1 }
        @{ Scenario = 'postLogin'; Logins = 1; Reads = 3; Posts = 1 }
        @{ Scenario = 'other'; Logins = 1; Reads = 2; Posts = 0 }
        @{ Scenario = 'missingUri'; Logins = 1; Reads = 2; Posts = 0 }
        @{ Scenario = 'offline'; Logins = 1; Reads = 2; Posts = 0 }
    ) {
        $trace = Invoke-SessionScenario $Scenario
        $trace.Failure | Should -Not -BeNullOrEmpty
        $trace.Sessions.Count | Should -Be $Logins
        $trace.Reads.Count | Should -Be $Reads
        $trace.Posts | Should -Be $Posts
        if ($Scenario -eq 'failedRetry') {
            $trace.Failure | Should -Be 'JobCan attendance sign-in failed.'
        }
        $trace.Output | Should -Not -Match 'editing completed!!|began work!!'
        if ($Scenario -notin 'offline', 'other', 'missingUri', 'postLogin') {
            $trace.Cached | Should -BeNullOrEmpty
        }
    }
}

Describe 'Attendance quiet mode' {
    It 'keeps data and diagnostics independent of host messages with <Mode>' -ForEach @(
        @{ Mode = 'defaults'; Options = @{} }
        @{ Mode = 'explicit false'; Options = @{ Quiet = $false } }
        @{ Mode = 'quiet'; Options = @{ Quiet = $true } }
        @{ Mode = 'verbose'; Options = @{ Verbose = $true } }
        @{ Mode = 'both'; Options = @{ Quiet = $true; Verbose = $true } }
    ) {
        $trace = Invoke-SessionScenario commands $Options
        $trace.Failure | Should -BeNullOrEmpty
        $trace.Records.Count | Should -Be 1
        $trace.Records[0].Date | Should -Be '2026-01-02'
        $trace.Posts | Should -Be 5
        $trace.Otp | Should -Be 1
        if ($Options.Quiet) {
            $trace.Messages.Count | Should -Be 0
        }
        else {
            $trace.Messages.Count | Should -Be 23
            $trace.Messages[0] | Should -BeExactly 'try to get attendances.'
            $trace.Messages[1] | Should -BeExactly 'Trying to connect JobCan Attendance...'
            $trace.Messages[2] | Should -BeLike 'Login succeed.*'
            $trace.Messages[3] | Should -BeLike 'Succeed to get content.*'
            $trace.Messages[7, 11, 15, 19] | Should -Be @('began work!! 😪', 'began rest!! 😪', 'finished rest!! 😭', 'finished work!! 🍻')
            $trace.Messages[-1] | Should -BeExactly 'editing completed!! 👍'
        }
        if ($Options.Verbose) {
            @($trace.Diagnostics -eq 'Attendance POST HTTP 200').Count | Should -Be 5
            $trace.Output | Should -Not -Match 'private-transport-data|token-1|CookieContainer'
        }
        else {
            $trace.Diagnostics.Count | Should -Be 0
        }
    }

    It 'preserves <Scenario> while suppressing messages' -ForEach @(
        @{ Scenario = 'expired'; Posts = 0; Records = 3 }
        @{ Scenario = 'blocked'; Posts = 0; Records = 1 }
        @{ Scenario = 'edit'; Posts = 2; Records = 1 }
        @{ Scenario = 'offline'; Posts = 0; Records = 1; ErrorPattern = 'Failed to get time record' }
        @{ Scenario = 'lateEdit'; Posts = 1; Records = 1; ErrorPattern = 'session expired' }
        @{ Scenario = 'postLogin'; Posts = 1; Records = 1; ErrorPattern = 'Could not confirm work_start' }
    ) {
        $trace = Invoke-SessionScenario $Scenario @{ Quiet = $true }
        if ($ErrorPattern) {
            $trace.Failure | Should -Match $ErrorPattern
        }
        else {
            $trace.Failure | Should -BeNullOrEmpty
            $trace.Otp | Should -Be 2
        }
        $trace.Messages.Count | Should -Be 0
        $trace.Records.Count | Should -Be $Records
        $trace.Posts | Should -Be $Posts
    }

    It 'only hides rejected punches in quiet mode' {
        $normal = Invoke-SessionScenario denied
        $quiet = Invoke-SessionScenario denied @{ Quiet = $true }
        $normal.Failure | Should -BeNullOrEmpty
        $quiet.Failure | Should -BeNullOrEmpty
        $normal.Posts | Should -Be 0
        $quiet.Posts | Should -Be 0
        $quiet.Lists | Should -Be 4
        @($normal.Messages -like 'Cannot record.*').Count | Should -Be 4
        $quiet.Messages.Count | Should -Be 0
    }

    It 'restores default output on the next call' {
        $trace = Invoke-SessionScenario defaults
        $trace.Failure | Should -BeNullOrEmpty
        $trace.Records.Count | Should -Be 2
        $trace.Messages.Count | Should -Be 2
        $trace.Messages[0] | Should -BeExactly 'try to get attendances.'
    }
}
