param (
    [string] $ModuleManifestPath = (Join-Path $PSScriptRoot '../PSJobCanAttendance/PSJobCanAttendance.psd1')
)

BeforeAll {
    $module = Import-Module $ModuleManifestPath -Force -PassThru -ErrorAction Stop
}

Describe 'Attendance eligibility' {
    It 'checks the requested event against the current day: <Case>' -ForEach @(
        @{ Case = 'empty'; Cells = '<td></td><td></td>'; Allowed = @() }
        @{ Case = 'year boundary'; Cells = '<td>09:00</td><td></td>'; Allowed = @('rest_start', 'rest_end') }
        @{ Case = 'working'; Cells = '<td>09:00</td><td></td>'; Allowed = @('rest_start', 'rest_end') }
        @{ Case = 'finished'; Cells = '<td>09:00</td><td>18:00</td>'; Allowed = @() }
        @{ Case = 'end only'; Cells = '<td></td><td>18:00</td>'; Allowed = 'error' }
        @{ Case = 'overnight'; Cells = '<td>23:00</td><td>32:30</td>'; Allowed = @() }
        @{ Case = 'missing columns'; Cells = '<td colspan="2">Leave</td>'; Allowed = 'error' }
        @{ Case = 'invalid time'; Cells = '<td>29:99</td><td></td>'; Allowed = 'error' }
        @{ Case = 'changed markup'; Cells = '<td><span>09:00</span></td><td>(勤務中)</td>'; Allowed = @('rest_start', 'rest_end') }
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

Describe 'Daily work punch history' {
    BeforeDiscovery {
        $form = '<form id="modifyForm" action="/employee/adit/insert" method="POST">' +
            '<input name="day" value="31"><input name="month" value="12"><input name="year" value="2025"></form>'
        $empty = '<div id="logs-table"><div class="jbc-text-muted">打刻一覧</div></div>'
        $table = '<div id="logs-table"><div><table><thead><tr><th>時刻</th><th>打刻区分</th>' +
            '<th>修正・削除・取下げ</th></tr></thead><tbody>{0}</tbody></table></div></div>'
        $start = '<tr><td>08:00<br/></td><td>出勤</td><td>承認済み<br/>修正削除</td></tr>'
        $end = '<tr><td>10:00</td><td>退勤</td><td>-<br/>修正削除</td></tr>'
        $deleted = '<tr><td><s>10:00</s><br/></td><td></td><td>-</td></tr>'
        $rests = '<tr><td>12:00</td><td>休憩開始</td><td>承認済み</td></tr><tr><td>13:00</td><td>休憩終了</td><td>承認済み</td></tr>'
    }

    It 'uses the requested day and sends only the eligible punch for <Case>' -ForEach @(
        @{ Case = 'no punches'; Html = $form + $empty; Allowed = 'work_start' }
        @{ Case = 'clocked in'; Html = $form + ($table -f $start); Allowed = 'work_end' }
        @{ Case = 'clocked out before scheduled breaks'; Html = $form + ($table -f ($start + $end + $rests)); Allowed = 'work_start' }
        @{ Case = 'deleted clock-out'; Html = $form + ($table -f ($start + $deleted + $rests)); Allowed = 'work_end' }
        @{ Case = 'deleted only'; Html = $form + ($table -f $deleted); Allowed = 'work_start' }
        @{ Case = 'second shift'; Html = $form + ($table -f ($start.Replace('08:', '11:') + $start + $end)); Allowed = 'work_end' }
        @{ Case = 'future start'; Html = $form + ($table -f $start.Replace('08:', '14:')); Allowed = 'none' }
        @{ Case = 'overnight end'; Html = $form + ($table -f ($start + $end.Replace('10:', '32:'))); Allowed = 'none' }
        @{ Case = 'regular punch layout'; Html = $form + '<div id="logs-table"><div><table><thead><tr><th>打刻区分</th><th>時刻</th><th>打刻方法</th><th>打刻場所</th><th>打刻備考等</th><th>修正・削除・取下げ</th></tr></thead>' +
            '<tbody><tr><td>出勤</td><td>08:00<br/></td><td>PC</td><td></td><td>退勤</td><td><form>-<br/><span>通信中</span><a>修正</a><a>削除</a></form></td></tr></tbody></table></div></div>'; Allowed = 'work_end' }
        @{ Case = 'wrong year'; Html = $form.Replace('2025','2024') + $empty }
        @{ Case = 'wrong month'; Html = $form.Replace('12','11') + $empty }
        @{ Case = 'duplicate date field'; Html = $form.Replace('</form>', '<input name="day" value="31"></form>') + $empty }
        @{ Case = 'incomplete row'; Html = $form + ($table -f ($start + '<tr><td>退勤</td>')) }
        @{ Case = 'partially struck time'; Html = $form + ($table -f $deleted.Replace('<s>10:00</s>', '<s>10</s>:00')) }
        @{ Case = 'partially struck active punch'; Html = $form + ($table -f $start.Replace('08:00','08:<s>00</s>')) }
        @{ Case = 'struck time with event'; Html = $form + ($table -f $start.Replace('08:00','<s>08:00</s>')) }
        @{ Case = 'wrong day'; Html = $form.Replace('31','30') + $empty }
        @{ Case = 'missing date'; Html = $empty }
        @{ Case = 'missing list'; Html = $form }
        @{ Case = 'two lists'; Html = $form + $empty + $empty }
        @{ Case = 'empty body'; Html = $form + ($table -f '') }
        @{ Case = 'wrong heading'; Html = $form + ($table.Replace('時刻','日時') -f $start) }
        @{ Case = 'invalid time'; Html = $form + ($table -f $start.Replace('08:00','48:00')) }
        @{ Case = 'pending'; Html = $form + ($table -f $start.Replace('承認済み','申請中')) }
        @{ Case = 'unknown punch'; Html = $form + ($table -f $start.Replace('出勤','不明')) }
        @{ Case = 'blank event'; Html = $form + ($table -f $start.Replace('出勤','')) }
        @{ Case = 'missing cell'; Html = $form + ($table -f $start.Replace('<td>出勤</td>','')) }
        @{ Case = 'end only'; Html = $form + ($table -f $end) }
        @{ Case = 'duplicate start'; Html = $form + ($table -f ($start + $start.Replace('08:', '09:'))) }
        @{ Case = 'same minute'; Html = $form + ($table -f ($start + $end.Replace('10:', '08:'))) }
        @{ Case = 'login page'; Html = '<form>Login</form>' }
    ) {
        & $module {
            param([string] $Html, [string] $Allowed)
            function Restore-JobCanAuthentication {}
            function Connect-JobCanCloudAttendance {}
            function Get-Date { [datetime]::new(2025, 12, 31, 11, 30, 0) }
            $requests = [Collections.Generic.List[string]]::new()
            $posts = [Collections.Generic.List[string]]::new()
            function Invoke-WebRequest($Method, $Uri, $WebSession, $Body) {
                $requests.Add("$Method $Uri")
                if ($Method -eq 'Post') {
                    $posts.Add($Body.adit_item)
                    return @{ StatusCode = 200; Content = '{"result":1}' }
                }
                if ($Uri -like '*/employee/attendance?*') {
                    $sheet = '<table><tr><th>日付</th><th>出勤時刻</th><th>退勤時刻</th><th>勤怠状況</th></tr>' +
                        '<tr><td><a href="?year=2025&month=12&day=31">12/31</a></td><td>08:00</td><td>(勤務中)</td><td></td></tr></table>'
                    return @{ StatusCode = 200; BaseResponse = @{ ResponseUri = [uri]$Uri }; Content = $sheet }
                }
                $content = if ($Uri -like '*/employee') { '<input name="token" type="hidden" value="dummy">' } else { $Html }
                return @{ StatusCode = 200; BaseResponse = @{ ResponseUri = [uri]$Uri }; Content = $content }
            }
            'work_end', 'work_start' | ForEach-Object {
                $event = $_
                $command = if ($event -eq 'work_start') { 'Send-JobCanBeginningWork' } else { 'Send-JobCanFinishingWork' }
                $requests.Clear()
                $posts.Clear()
                $action = { & $command -AditGroupId 1 -Quiet -ErrorAction Stop }
                if ($Allowed) {
                    & $action
                }
                else {
                    $action | Should -Throw
                }
                $posts.Count | Should -Be ([int]($event -eq $Allowed))
                $requests[0] | Should -BeExactly 'Get https://ssl.jobcan.jp/employee/adit/modify/?year=2025&month=12&day=31'
                if ($posts.Count) {
                    $posts[0] | Should -BeExactly $event
                }
                else {
                    $requests.Count | Should -Be 1
                }
            }
        } $Html $Allowed
    }
}
