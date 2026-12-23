param (
    [string] $ModuleManifestPath = (Join-Path $PSScriptRoot '../PSJobCanAttendance/PSJobCanAttendance.psd1')
)

BeforeAll {
    $module = Import-Module $ModuleManifestPath -Force -PassThru -ErrorAction Stop
}

Describe 'Punch form token' {
    It 'checks the token before sending a punch: <Case>' -ForEach @(
        @{ Case = 'single input'; Html = '<input name="token" type="hidden" value="dummy">'; Expected = 'dummy' }
        @{ Case = 'later option'; Html = '<input name="token" type="hidden" value="dummy"><select><option value="10">Group</option></select>'; Expected = 'dummy' }
        @{ Case = 'reordered attributes'; Html = "<INPUT value='dummy' `n NAME='token' />"; Expected = 'dummy' }
        @{ Case = 'commented token only'; Html = '<!--<input name="token" value="wrong">-->'; Expected = $null }
        @{ Case = 'ignored markup'; Html = '<script>"<input name=token value=wrong>"</script><style>/* <input name="token" value="wrong"> */</style><!--<input name="token" value="wrong">--><input name="token" value="dummy">'; Expected = 'dummy' }
        @{ Case = 'quoted pseudo input'; Html = '<div title=''<input name="token" value="wrong">''></div><input title="a > b" name="TOKEN"value="a&amp;b">'; Expected = 'a&b' }
        @{ Case = 'unquoted attributes'; Html = '<input name=token value=dummy>'; Expected = 'dummy' }
        @{ Case = 'closing input'; Html = '</input name="token" value="wrong">'; Expected = $null }
        @{ Case = 'missing'; Html = '<input name="other" value="10">'; Expected = $null }
        @{ Case = 'missing value'; Html = '<input name="token"><option value="10">'; Expected = $null }
        @{ Case = 'empty'; Html = '<input name="token" value="">'; Expected = $null }
        @{ Case = 'blank'; Html = '<input name="token" value=" ">'; Expected = $null }
        @{ Case = 'duplicate'; Html = '<input name="token" value="first"><input name="token" value="second">'; Expected = $null }
    ) {
        & $module {
            param($Html, $Expected)
            $posts = [Collections.Generic.List[string]]::new()
            function Invoke-WebRequest($Method, $Uri, $WebSession, $Body) {
                if ($Method -eq 'Get' -and $Uri -eq 'https://ssl.jobcan.jp/employee') {
                    return @{ BaseResponse = @{ ResponseUri = [uri]$Uri }; Content = $Html }
                }
                if ($Method -eq 'Post' -and $Uri -eq 'https://ssl.jobcan.jp/employee/index/adit') {
                    $posts.Add($Body.token)
                    return @{ StatusCode = 200; Content = '{"result":1}' }
                }
                throw "Unexpected request to $Uri"
            }

            if ($null -eq $Expected) {
                { Send-TimeRecord -TimeRecordEvent work_end -AditGroupId 10 6>$null } |
                    Should -Throw '*punch token*'
                $posts.Count | Should -Be 0
                return
            }
            $messages = Send-TimeRecord -TimeRecordEvent work_end -AditGroupId 10 -Verbose 4>&1 6>$null
            ($messages | Out-String) | Should -Not -Match 'dummy'
            $posts.Count | Should -Be 1
            $posts[0] | Should -BeExactly $Expected
        } $Html $Expected
    }
}
