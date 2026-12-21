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

            $posts = [Collections.Generic.List[string]]::new()
            function Invoke-WebRequest($Method, $Uri, $WebSession, $Body) {
                if ($Method -eq 'Get' -and $Uri -in @('https://ssl.jobcan.jp/employee', 'https://ssl.jobcan.jp/employee/adit/modify/')) {
                    $fields = @(
                        '<input name="token" type="hidden" value="dummy">'
                        '<input name="client_id" type="hidden" value="1">'
                        '<input name="employee_id" type="hidden" value="2">'
                    )
                    return @{ BaseResponse = @{ ResponseUri = [uri]$Uri }; Content = $fields -join [Environment]::NewLine }
                }
                $path = 'adit/insert'
                if ($Case -eq 'punch') {
                    $path = 'index/adit'
                }
                if ($Method -ne 'Post' -or $Uri -ne "https://ssl.jobcan.jp/employee/$path") {
                    throw "Unexpected request to $Uri"
                }
                $posts.Add($Uri)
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
            $output = [Collections.Generic.List[string]]::new()
            $failure = $null
            try {
                & {
                    switch ($Case) {
                        'punch' { Send-JobCanBeginningWork -AditGroupId 1 }
                        'array' { Edit-JobCanAttendance -RecordTime $times -TimeRecordEvent work_start -AditGroupId 1 }
                        'pipeline' { $times | Edit-JobCanAttendance -TimeRecordEvent work_start -AditGroupId 1 }
                    }
                } 6>&1 | ForEach-Object { $output.Add($_.ToString()) }
            }
            catch {
                $failure = $_.Exception
            }

            $completed = @($output -match 'began work!!|editing completed!!').Count
            $sent = @($output -like 'Succeed to send time record.*').Count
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
                $failure.Message | Should -BeLike '*work_start*Check*before retrying*'
                if ($Response -eq 'offline') {
                    $failure.InnerException.Message | Should -Be 'offline'
                }
                $completed | Should -Be 0
                if ($Case -eq 'punch') {
                    $posts.Count | Should -Be 1
                    $sent | Should -Be 0
                }
                else {
                    $failure.Message | Should -BeLike '*2026-01-02*'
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
    }

    It 'sends the employee ID as the token for <Case>' -ForEach @(
        @{ Case = 'fields on one line'; Html = $form }
    ) {
        & $module {
            param([string] $Html)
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

            Edit-JobCanAttendance -RecordTime ([datetime]::new(2026, 1, 2, 9, 0, 0)) -TimeRecordEvent work_start -AditGroupId 1 6>$null
            $posts.Count | Should -Be 1
            $posts[0].token | Should -BeExactly '2'
            $posts[0].client_id | Should -BeExactly '1'
            $posts[0].employee_id | Should -BeExactly '2'
        } $Html
    }
}
