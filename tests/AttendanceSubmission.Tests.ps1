param (
    [string] $ModuleManifestPath = (Join-Path $PSScriptRoot '../PSJobCanAttendance/PSJobCanAttendance.psd1')
)

BeforeAll {
    $module = Import-Module $ModuleManifestPath -Force -PassThru -ErrorAction Stop
}

Describe 'Attendance submission results' {
    It 'checks the submission result for <Case> with <Response>' -ForEach @(
        'punch', 'array', 'pipeline' | ForEach-Object {
            $scenario = $_
            'confirmed', 'zero', 'missing', 'string', 'boolean', 'array', 'empty', 'login', 'invalid', 'offline', 'redirect' | ForEach-Object {
                @{ Case = $scenario; Response = $_ }
            }
        }
    ) {
        & $module {
            param($Case, $Response)

            function Restore-JobCanAuthentication {}
            function Connect-JobCanCloudAttendance {}
            function Test-CanRecord { return $true }

            $previousSession = $script:MySession
            $session = [Microsoft.PowerShell.Commands.WebRequestSession]::new()
            $script:MySession = $session
            $posts = [Collections.Generic.List[hashtable]]::new()
            function Invoke-WebRequest {
                [CmdletBinding()]
                param([string] $Method, [uri] $Uri, [Microsoft.PowerShell.Commands.WebRequestSession] $WebSession, [hashtable] $Body)
                if ($Method -eq 'Get' -and $Uri -in @('https://ssl.jobcan.jp/employee', 'https://ssl.jobcan.jp/employee/adit/modify/')) {
                    $fields = @(
                        '<input name="token" type="hidden" value="dummy">'
                        '<input name="client_id" type="hidden" value="1">'
                        '<input name="employee_id" type="hidden" value="2">'
                    )
                    $content = $fields -join [Environment]::NewLine
                    if ($Uri -like '*/adit/modify/') {
                        $content = '<form id="modifyForm" method="POST" action="/employee/adit/insert">' + $content + '</form>'
                    }
                    return @{ BaseResponse = @{ ResponseUri = [uri]$Uri }; Content = $content }
                }
                $path = 'adit/insert'
                if ($Case -eq 'punch') {
                    $path = 'index/adit'
                }
                if ($Method -ne 'Post' -or $Uri -ne "https://ssl.jobcan.jp/employee/$path") {
                    throw "Unexpected request to $Uri"
                }
                $posts.Add(@{ Session = $WebSession; Body = $Body; ErrorAction = $PSBoundParameters['ErrorAction'] })
                $content = '{"result":1,"log_table":"<table></table>","refresh":1}'
                if ($Case -eq 'punch') {
                    $content = '{"result":1,"state":3,"current_status":"working"}'
                }
                if ($Case -eq 'punch' -or $posts.Count -eq 2) {
                    switch ($Response) {
                        'zero' { $content = '{"result":0}' }
                        'missing' { $content = '{}' }
                        'string' { $content = '{"result":"1"}' }
                        'boolean' { $content = '{"result":true}' }
                        'array' { $content = '[{"result":1}]' }
                        'empty' { $content = '' }
                        'login' { $content = '<html>login</html>' }
                        'invalid' { $content = 'ERROR rejected' }
                        'offline' { throw 'offline' }
                        'redirect' { return @{ StatusCode = 302; Content = $content } }
                    }
                }
                return @{ StatusCode = 200; Content = $content }
            }

            $times = 1..3 | ForEach-Object { [datetime]::new(2026, 1, $_, 9, 0, 0) }
            $output = [Collections.Generic.List[object]]::new()
            $failure = $null
            try {
                & {
                    switch ($Case) {
                        'punch' { Send-JobCanBeginningWork -AditGroupId 1 }
                        'array' { Edit-JobCanAttendance -RecordTime $times -TimeRecordEvent work_start -AditGroupId 1 }
                        'pipeline' { $times | Edit-JobCanAttendance -TimeRecordEvent work_start -AditGroupId 1 }
                    }
                } 6>&1 | ForEach-Object { $output.Add($_) }
            }
            catch {
                $failure = $_.Exception
            }
            finally {
                $script:MySession = $previousSession
            }

            $output | Where-Object { $_ -isnot [System.Management.Automation.InformationRecord] } | Should -BeNullOrEmpty
            $day = 0
            $posts | ForEach-Object {
                $day++
                [object]::ReferenceEquals($_.Session, $session) | Should -BeTrue
                $_.ErrorAction | Should -Be 'Stop'
                $_.Body.adit_item | Should -BeExactly 'work_start'
                if ($Case -ne 'punch') {
                    $_.Body.year | Should -Be 2026
                    $_.Body.month | Should -Be 1
                    $_.Body.day | Should -Be $day
                    $_.Body.time | Should -BeExactly '0900'
                }
            }
            $completed = @($output -match 'began work!!|editing completed!!').Count
            $sent = @($output -like 'Succeed to send time record.*').Count
            @($output -like '* AditGroupId=1').Count | Should -Be $sent
            if ($Response -eq 'confirmed') {
                $failure | Should -BeNullOrEmpty
                $expected = if ($Case -eq 'punch') {
                    1
                }
                else {
                    3
                }
                $posts.Count | Should -Be $expected
                $sent | Should -Be $expected
                $completed | Should -Be 1
            }
            else {
                if ($Response -eq 'offline') {
                    $failure.InnerException.Message | Should -Be 'offline'
                }
                $completed | Should -Be 0
                if ($Case -eq 'punch') {
                    $failure.Message | Should -BeExactly 'Could not confirm work_start. Check your attendance before retrying.'
                    $posts.Count | Should -Be 1
                    $sent | Should -Be 0
                }
                else {
                    $failure.Message | Should -BeExactly 'Could not confirm work_start at 2026-01-02 09:00. Check the edit history before retrying.'
                    $posts.Count | Should -Be 2
                    $sent | Should -Be 1
                }
            }
        } $Case $Response
    }
}

Describe 'Submission response parsing under StrictMode' {
    It 'returns a boolean for <Content>' -ForEach @(
        @{ Content = '{"result":1}'; Expected = $true }
        @{ Content = '{}'; Expected = $false }
        @{ Content = '{"result":null}'; Expected = $false }
        @{ Content = ''; Expected = $false }
        @{ Content = '{invalid'; Expected = $false }
    ) {
        $actual = & $module {
            param([string] $Content)
            Set-StrictMode -Version Latest
            Test-AttendanceSubmission -StatusCode 200 -Content $Content
        } $Content
        $actual | Should -BeOfType ([bool])
        $actual | Should -Be $Expected
    }
}

Describe 'Attendance edit form' {
    BeforeDiscovery {
        $form = '<form id="modifyForm" method="POST" action="/employee/adit/insert">' +
            '<input name="token" type="hidden" value="dummy">' +
            '<input name="client_id" type="hidden" value="1">' +
            '<input name="employee_id" type="hidden" value="2"></form>'
        $other = $form.Replace('modifyForm', 'logs-form').Replace('dummy', 'decoy').Replace('value="1"', 'value="3"').Replace('value="2"', 'value="4"')
    }

    It 'checks the registration form: <Case>' -ForEach @(
        @{ Case = 'adjacent attributes and quoted delimiter'; Html = $form.Replace('<input name=', '<input title="a > b"name='); Valid = $true }
        @{ Case = 'quoted form boundary'; Html = $form.Replace('<input name="token"', '<input title="</form>" name="token"'); Valid = $true }
        @{ Case = 'wrong field case'; Html = $form.Replace('client_id', 'CLIENT_ID'); Valid = $false }
        @{ Case = 'wrong form case'; Html = $form.Replace('modifyForm', 'modifyform'); Valid = $false }
        @{ Case = 'valid then incomplete duplicate'; Html = $form + $form.Replace('</form>', ''); Valid = $false }
        @{ Case = 'valid then nested duplicate'; Html = $form + $form.Replace('</form>', '') + $other; Valid = $false }
        @{ Case = 'unclosed at end'; Html = $form.Replace('</form>', ''); Valid = $false }
        @{ Case = 'fields on one line'; Html = $form; Valid = $true }
        @{ Case = 'other forms first'; Html = ($other * 6) + $form; Valid = $true }
        @{ Case = 'comments and scripts'; Html = "<!--$form--><script>$form</script>$form"; Valid = $true }
        @{ Case = 'reordered attributes'; Html = $form.Replace('name="token" type="hidden" value="dummy"', "value='dummy'`n name='token'"); Valid = $true }
        @{ Case = 'missing form'; Html = $other; Valid = $false }
        @{ Case = 'duplicate form'; Html = $form + $form; Valid = $false }
        @{ Case = 'wrong action'; Html = $form.Replace('/insert', '/delete'); Valid = $false }
        @{ Case = 'query only'; Html = $form.Replace('/employee/', '/other?next=/employee/'); Valid = $false }
        @{ Case = 'wrong method'; Html = $form.Replace('POST', 'GET'); Valid = $false }
        @{ Case = 'unclosed form'; Html = $form.Replace('</form>', '') + $other; Valid = $false }
        'token', 'client_id', 'employee_id' | ForEach-Object {
            @{ Case = "missing $_"; Html = $other + $form.Replace($_, 'unrelated'); Valid = $false }
            @{ Case = "duplicate $_"; Html = $form.Replace('</form>', ('<input name="{0}" value="extra"></form>' -f $_)); Valid = $false }
            @{ Case = "empty $_"; Html = $form.Replace(('name="{0}" type="hidden" value=' -f $_), ('name="{0}" value=" " data-other=' -f $_)); Valid = $false }
        }
    ) {
        & $module {
            param([string] $Html, [bool] $Valid)
            function Restore-JobCanAuthentication {}
            function Connect-JobCanCloudAttendance {}
            $posts = [Collections.Generic.List[hashtable]]::new()
            function Invoke-WebRequest($Method, $Uri, $WebSession, $Body) {
                if ($Method -eq 'Get' -and $Uri -eq 'https://ssl.jobcan.jp/employee/adit/modify/') {
                    return @{ BaseResponse = @{ ResponseUri = [uri]$Uri }; Content = $Html }
                }
                if ($Method -eq 'Post' -and $Uri -eq 'https://ssl.jobcan.jp/employee/adit/insert') {
                    $posts.Add($Body)
                    return @{ StatusCode = 200; Content = '{"result":1}' }
                }
                throw "Unexpected request to $Uri"
            }

            $messages = [Collections.Generic.List[string]]::new()
            $failure = $null
            try {
                Edit-JobCanAttendance -RecordTime ([datetime]::new(2026, 1, 2, 9, 0, 0)) -TimeRecordEvent work_start -AditGroupId 1 -ErrorAction Stop 6>&1 |
                    ForEach-Object { $messages.Add($_.ToString()) }
            }
            catch {
                $failure = $_.Exception.Message
            }
            if (!$Valid) {
                $failure | Should -BeLike '*attendance edit*'
                $failure | Should -Not -Match 'dummy|decoy|extra'
                $posts.Count | Should -Be 0
                ($messages -join ' ') | Should -Not -Match 'editing completed!!'
                return
            }
            $failure | Should -BeNullOrEmpty
            $posts.Count | Should -Be 1
            $posts[0].token | Should -BeExactly 'dummy'
            $posts[0].client_id | Should -BeExactly '1'
            $posts[0].employee_id | Should -BeExactly '2'
        } $Html $Valid
    }
}
