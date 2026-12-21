param (
    [string] $ModuleManifestPath = (Join-Path $PSScriptRoot '../PSJobCanAttendance/PSJobCanAttendance.psd1')
)

BeforeAll {
    $module = Import-Module $ModuleManifestPath -Force -PassThru -ErrorAction Stop
}

Describe 'Attendance submission results' {
    It 'reports success despite an unrecognized HTTP 200 response: <Case>' -ForEach @(
        @{ Case = 'punch'; Count = 1; Message = 'began work!!' }
        @{ Case = 'array'; Count = 3; Message = 'editing completed!!' }
        @{ Case = 'pipeline'; Count = 3; Message = 'editing completed!!' }
    ) {
        & $module {
            param($Case, $Count, $Message)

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
                    return @{ Content = $fields -join [Environment]::NewLine }
                }
                $path = 'adit/insert'
                if ($Case -eq 'punch') {
                    $path = 'index/adit'
                }
                if ($Method -ne 'Post' -or $Uri -ne "https://ssl.jobcan.jp/employee/$path") {
                    throw "Unexpected request to $Uri"
                }
                $posts.Add($Uri)
                # These synthetic bodies do not describe JobCan's response format.
                if ($Case -eq 'punch' -or $posts.Count -eq 2) {
                    return @{ StatusCode = 200; Content = 'ERROR rejected' }
                }
                return @{ StatusCode = 200; Content = 'ok' }
            }

            $times = 1..3 | ForEach-Object { [datetime]::new(2026, 1, $_, 9, 0, 0) }
            $output = & {
                switch ($Case) {
                    'punch' { Send-JobCanBeginningWork -AditGroupId 1 }
                    'array' { Edit-JobCanAttendance -RecordTime $times -TimeRecordEvent work_start -AditGroupId 1 }
                    'pipeline' { $times | Edit-JobCanAttendance -TimeRecordEvent work_start -AditGroupId 1 }
                }
            } 6>&1 | ForEach-Object { $_.ToString() }

            $posts.Count | Should -Be $Count
            @($output -like 'Succeed to send time record.*').Count | Should -Be $Count
            @($output -like "$Message*").Count | Should -Be 1
        } $Case $Count $Message
    }
}
