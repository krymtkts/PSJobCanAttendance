param (
    [string] $ModuleManifestPath = (Join-Path $PSScriptRoot '../PSJobCanAttendance/PSJobCanAttendance.psd1')
)

BeforeAll {
    $module = Import-Module $ModuleManifestPath -Force -PassThru -ErrorAction Stop
}

Describe 'Attendance eligibility' {
    It 'checks the requested event against the current day: <Case>' -ForEach @(
        @{ Case = 'empty'; Cells = '<td></td><td></td>'; Allowed = 'work_start' }
        @{ Case = 'year boundary'; Cells = '<td>09:00</td><td></td>'; Allowed = @('work_end', 'rest_start', 'rest_end') }
        @{ Case = 'working'; Cells = '<td>09:00</td><td></td>'; Allowed = @('work_end', 'rest_start', 'rest_end') }
        @{ Case = 'finished'; Cells = '<td>09:00</td><td>18:00</td>'; Allowed = @() }
        @{ Case = 'end only'; Cells = '<td></td><td>18:00</td>'; Allowed = 'error' }
        @{ Case = 'overnight'; Cells = '<td>23:00</td><td>32:30</td>'; Allowed = @() }
        @{ Case = 'missing columns'; Cells = '<td colspan="2">Leave</td>'; Allowed = 'error' }
        @{ Case = 'invalid time'; Cells = '<td>29:99</td><td></td>'; Allowed = 'error' }
        @{ Case = 'changed markup'; Cells = '<td><span>09:00</span></td><td>(勤務中)</td>'; Allowed = @('work_end', 'rest_start', 'rest_end') }
        @{ Case = 'missing day'; Cells = ''; Allowed = 'error' }
        @{ Case = 'login page'; Cells = ''; Allowed = 'error' }
        @{ Case = 'network error'; Cells = ''; Allowed = 'error' }
    ) {
        # Run in module scope to include the two private rest commands.
        & $module {
            param($Case, $Cells, $Allowed)
            function Restore-JobCanAuthentication {}
            function Connect-JobCanCloudAttendance {}
            function Get-Date {
                if ($Case -eq 'year boundary' -and $clock.Read) { return [datetime]::new(2026, 1, 1) }
                $clock.Read = $true
                [datetime]::new(2025, 12, 31, 23, 59, 59, 999)
            }
            $clock = @{ Read = $false }
            $posts = [Collections.Generic.List[string]]::new()
            $requests = [Collections.Generic.List[string]]::new()
            function Invoke-WebRequest($Method, $Uri, $WebSession, $Body) {
                if ($Uri -like '*/employee/attendance*') {
                    $requests.Add($Uri)
                    if ($Case -eq 'network error') { throw 'offline' }
                    if ($Case -eq 'login page') { return @{ BaseResponse = @{ ResponseUri = [uri]$Uri }; Content = '<form>Login</form>' } }
                    $html = '<table><tr><th>日付</th><th>出勤時刻</th><th>退勤時刻</th><th>勤怠状況</th></tr>'
                    $html += '<tr><td><a href="?year=2025&month=12&day=30">12/30</a></td><td></td><td></td><td>有</td></tr>'
                    if ($Cells) {
                        $html += '<tr><td><a href="?year=2025&amp;month=12&amp;day=31">12/31</a></td>' + $Cells + '<td></td></tr>'
                    }
                    return @{ BaseResponse = @{ ResponseUri = [uri]$Uri }; Content = $html + '</table>' }
                }
                if ($Method -eq 'Get' -and $Uri -like '*/employee') {
                    return @{ BaseResponse = @{ ResponseUri = [uri]$Uri }; Content = '<input name="token" type="hidden" value="dummy">' }
                }
                if ($Method -eq 'Post' -and $Uri -like '*/employee/index/adit') {
                    $posts.Add($Body.adit_item)
                    return @{ StatusCode = 200; Content = '{"result":1,"state":3,"current_status":"working"}' }
                }
                throw "Unexpected request to $Uri"
            }
            $commands = @{
                work_start = 'Send-JobCanBeginningWork'
                work_end = 'Send-JobCanFinishingWork'
                rest_start = 'Send-JobCanBeginningRest'
                rest_end = 'Send-JobCanFinishingRest'
            }
            foreach ($event in $commands.Keys) {
                $clock.Read = $false
                $posts.Clear()
                $requests.Clear()
                $action = { & $commands[$event] -AditGroupId 10 -ErrorAction Stop 6>$null }
                if ('error' -in $Allowed) {
                    if ($Case -in 'network error', 'login page', 'invalid time', 'missing columns') {
                        $action | Should -Throw '*Failed to get time record*'
                    }
                    else {
                        $action | Should -Throw '*Cannot determine punch eligibility*'
                    }
                }
                else {
                    & $action
                }
                $requests.Count | Should -Be 1
                $requests[0] | Should -Be 'https://ssl.jobcan.jp/employee/attendance?year=2025&month=12'
                $posts.Count | Should -Be ([int]($event -in $Allowed)) -Because $event
                if ($posts.Count) { $posts[0] | Should -Be $event }
            }
        } $Case $Cells $Allowed
    }
}
