param (
    [string] $ModuleManifestPath = (Join-Path $PSScriptRoot '../PSJobCanAttendance/PSJobCanAttendance.psd1')
)

BeforeAll {
    $module = Import-Module $ModuleManifestPath -Force -PassThru -ErrorAction Stop
}

Describe 'Punch form token' {
    It 'sends the captured value for <Case>' -ForEach @(
        @{ Case = 'single input'; Html = '<input name="token" type="hidden" value="dummy">'; Expected = 'dummy' }
        @{ Case = 'later option'; Html = '<input name="token" type="hidden" value="dummy"><select><option value="10">Group</option></select>'; Expected = '10' }
    ) {
        & $module {
            param($Html, $Expected)
            $posts = [Collections.Generic.List[string]]::new()
            function Invoke-WebRequest($Method, $Uri, $WebSession, $Body) {
                if ($Method -eq 'Get' -and $Uri -eq 'https://ssl.jobcan.jp/employee') {
                    return @{ Content = $Html }
                }
                if ($Method -eq 'Post' -and $Uri -eq 'https://ssl.jobcan.jp/employee/index/adit') {
                    $posts.Add($Body.token)
                    return @{ StatusCode = 200; Content = '{"result":1}' }
                }
                throw "Unexpected request to $Uri"
            }

            Send-TimeRecord -TimeRecordEvent work_end -AditGroupId 10 6>$null
            $posts.Count | Should -Be 1
            $posts[0] | Should -BeExactly $Expected
        } $Html $Expected
    }
}
