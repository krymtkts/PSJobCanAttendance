param (
    [string] $ModuleManifestPath = (Join-Path $PSScriptRoot '../PSJobCanAttendance/PSJobCanAttendance.psd1')
)

BeforeAll {
    $module = Import-Module $ModuleManifestPath -Force -PassThru -ErrorAction Stop
}

Describe 'Daily break punch history' {
    BeforeDiscovery {
        $shift = '08:00 出勤'
        $lunch = '12:00 休憩開始 承認済み', '13:00 休憩終了 承認済み'
    }

    It 'checks both break commands for <Case>' -ForEach @(
        @{ Case = 'before work'; Rows = @(); Allowed = 'none' }
        @{ Case = 'working'; Rows = @($shift); Allowed = 'rest_start' }
        @{ Case = 'after work'; Rows = @($shift, '09:00 退勤'); Allowed = 'none' }
        @{ Case = 'later shift'; Rows = @($shift, '09:00 退勤', '09:30 出勤'); Allowed = 'rest_start' }
        @{ Case = 'future shift'; Rows = @('11:00 出勤'); Allowed = 'none' }
        @{ Case = 'before lunch'; Rows = @($shift) + $lunch; Allowed = 'rest_start' }
        @{ Case = 'lunch start'; Rows = @($shift) + $lunch; At = '12:00'; Allowed = 'none' }
        @{ Case = 'during lunch'; Rows = @($shift) + $lunch; At = '12:30'; Allowed = 'none' }
        @{ Case = 'lunch end'; Rows = @($shift) + $lunch; At = '13:00'; Allowed = 'none' }
        @{ Case = 'after lunch'; Rows = @($shift) + $lunch; At = '13:01'; Allowed = 'rest_start' }
        @{ Case = 'open break'; Rows = @($shift, '09:00 休憩開始'); Allowed = 'rest_end' }
        @{ Case = 'second break'; Rows = @('15:00 休憩開始', $shift) + $lunch; At = '15:30'; Allowed = 'rest_end' }
        @{ Case = 'two completed breaks'; Rows = @($shift, '15:00 休憩開始', '15:15 休憩終了') + $lunch; At = '16:00'; Allowed = 'rest_start' }
        @{ Case = 'deleted break'; Rows = @($shift, '09:00 削除'); Allowed = 'rest_start' }
        @{ Case = 'year boundary'; Rows = @('23:00 出勤','23:20 休憩開始','24:30 休憩終了'); At = '23:59'; Allowed = 'none' }
        @{ Case = 'open break before lunch'; Rows = @($shift, '09:45 休憩開始') + $lunch; Allowed = 'rest_end' }
        @{ Case = 'same minute as break start'; Rows = @($shift, '10:00 休憩開始'); Allowed = 'none' }
        @{ Case = 'future break end only'; Rows = @($shift, '12:00 休憩終了') }
        @{ Case = 'duplicate future start'; Rows = @($shift, '11:30 休憩開始') + $lunch }
        @{ Case = 'duplicate future end'; Rows = @($shift, '14:00 休憩終了') + $lunch; At = '12:30' }
        @{ Case = 'clocked out on break'; Rows = @($shift, '09:00 休憩開始', '09:30 退勤') }
        @{ Case = 'break before work'; Rows = @('07:30 休憩開始', $shift) }
        @{ Case = 'duplicate clock-in'; Rows = @($shift, '09:30 出勤') }
        @{ Case = 'before overnight break'; Rows = @('23:00 出勤', '24:00 休憩開始', '25:00 休憩終了'); At = '23:30'; Allowed = 'rest_start' }
        @{ Case = 'pending'; Rows = @($shift, '09:00 休憩開始 申請中') }
        @{ Case = 'duplicate start'; Rows = @($shift, '09:00 休憩開始', '09:15 休憩開始') }
        @{ Case = 'missing start'; Rows = @($shift, '09:00 休憩終了') }
        @{ Case = 'same minute'; Rows = @($shift, '09:00 休憩開始', '09:00 休憩終了') }
        @{ Case = 'same minute as clock-in'; Rows = @($shift, '08:00 休憩開始') }
        @{ Case = 'end only'; Rows = @('09:00 退勤') }
        @{ Case = 'missing columns'; Rows = @($shift) }
        @{ Case = 'invalid time'; Rows = @($shift, '09:99 休憩開始') }
        @{ Case = 'wrong day'; Rows = @($shift) }
        @{ Case = 'login page'; Rows = @() }
        @{ Case = 'network error'; Rows = @() }
    ) {
        & $module {
            param([string] $Case, [string[]] $Rows, [string] $Allowed, [string] $At)
            function Restore-JobCanAuthentication {}
            function Connect-JobCanCloudAttendance {}
            $fixedTime = [datetime]::new(2025, 12, 31, 10, 0, 0)
            if ($At) {
                $fixedTime = $fixedTime.Date.Add([timespan]::Parse($At))
            }
            function Get-Date { $fixedTime }
            $posts = [Collections.Generic.List[string]]::new()
            $requests = [Collections.Generic.List[string]]::new()
            $history = '<form method="POST" action="/employee/adit/insert" id="modifyForm">' +
                '<input name="year" value="2025"><input name="month" value="12"><input name="day" value="31"></form>'
            $history += '<div id="logs-table">'
            if ($Rows.Count) {
                $history += '<table><tr><th>打刻区分</th><th>時刻</th><th>修正・削除・取下げ</th></tr>'
                $Rows | ForEach-Object {
                    $time, $event, $status = $_ -split ' '
                    if (!$status) { $status = '-' }
                    if ($event -eq '削除') {
                        $event = ''
                        $time = "<s>$time</s>"
                    }
                    $history += "<tr><td>$event</td><td>$time</td><td>$status</td></tr>"
                }
                $history += '</table>'
            }
            else {
                $history += '<div class="jbc-text-muted">打刻一覧</div>'
            }
            $history += '</div>'
            switch ($Case) {
                'missing columns' { $history = $history.Replace('<th>時刻</th>', '') }
                'wrong day' { $history = $history.Replace('value="31"', 'value="30"') }
                'login page' { $history = '<form>Login</form>' }
            }
            function Invoke-WebRequest($Method, $Uri, $WebSession, $Body) {
                $requests.Add("$Method $Uri")
                if ($Uri -like '*/employee/attendance?*') {
                    $sheet = '<table><tr><th>日付</th><th>出勤時刻</th><th>退勤時刻</th><th>勤怠状況</th></tr>' +
                        '<tr><td><a href="?year=2025&month=12&day=31">12/31</a></td><td>08:00</td><td>(勤務中)</td><td></td></tr></table>'
                    return @{ StatusCode = 200; BaseResponse = @{ ResponseUri = [uri]$Uri }; Content = $sheet }
                }
                if ($Method -eq 'Get' -and $Uri -like '*/employee/adit/modify/?*') {
                    if ($Case -eq 'network error') { throw 'offline' }
                    return @{ StatusCode = 200; BaseResponse = @{ ResponseUri = [uri]$Uri }; Content = $history }
                }
                if ($Method -eq 'Get' -and $Uri -like '*/employee') {
                    return @{ StatusCode = 200; BaseResponse = @{ ResponseUri = [uri]$Uri }; Content = '<input name="token" type="hidden" value="dummy">' }
                }
                if ($Method -eq 'Post' -and $Uri -like '*/employee/index/adit') {
                    $posts.Add($Body.adit_item)
                    return @{ StatusCode = 200; Content = '{"result":1}' }
                }
                throw "Unexpected request to $Uri"
            }
            $commands = @{
                rest_start = 'Send-JobCanBeginningRest'
                rest_end = 'Send-JobCanFinishingRest'
            }
            $commands.Keys | ForEach-Object {
                $event = $_
                $posts.Clear()
                $requests.Clear()
                $action = { & $commands[$event] -AditGroupId 10 -Quiet -ErrorAction Stop }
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
        } $Case $Rows $Allowed $At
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

    It 'lets the caller choose whether a region must be unique' {
        & $module {
            $page = '<div id="panel">first</div><div id="panel">second</div>'
            (Find-HtmlRegion -Content $page -Tag div -Id panel).Inner | Should -BeExactly 'first'
            { Find-HtmlRegion -Content $page -Tag div -Id panel -RequireUnique } | Should -Throw '*Ambiguous*'
        }
    }

    It 'rejects invalid region arguments before searching the page' {
        & $module {
            { Find-HtmlRegion -Content ' ' -Tag div -Id panel } | Should -Throw -ExceptionType ([System.Management.Automation.ParameterBindingException])
            { Find-HtmlRegion -Content '<div></div>' -Tag '<div>' -Id panel } | Should -Throw -ExceptionType ([System.Management.Automation.ParameterBindingException])
            { Find-HtmlRegion -Content '<div></div>' -Tag div -Id 'two words' } | Should -Throw -ExceptionType ([System.Management.Automation.ParameterBindingException])
        }
    }

    It 'uses the requested day and sends only the eligible punch for <Case>' -ForEach @(
        @{ Case = 'date after quoted delimiter'; Html = $form.Replace('<input name=', '<input title="x > y" name=') + $empty; Allowed = 'work_start' }
        @{ Case = 'no punches'; Html = $form + $empty; Allowed = 'work_start' }
        @{ Case = 'clocked in'; Html = $form + ($table -f $start); Allowed = 'work_end' }
        @{ Case = 'clocked out before scheduled breaks'; Html = $form + ($table -f ($start + $end + $rests)); Allowed = 'work_start' }
        @{ Case = 'deleted clock-out'; Html = $form + ($table -f ($start + $deleted + $rests)); Allowed = 'work_end' }
        @{ Case = 'deleted edit'; Html = $form + ($table -f ($start + $deleted.Replace('>-<', '>削除済み<'))); Allowed = 'work_end' }
        @{ Case = 'unstruck deletion label'; Html = $form + ($table -f $deleted.Replace('>-<', '>削除済み<').Replace('<s>10:00</s>', '10:00')) }
        @{ Case = 'deleted only'; Html = $form + ($table -f $deleted); Allowed = 'work_start' }
        @{ Case = 'second shift'; Html = $form + ($table -f ($start.Replace('08:', '11:') + $start + $end)); Allowed = 'work_end' }
        @{ Case = 'future start'; Html = $form + ($table -f $start.Replace('08:', '14:')); Allowed = 'none' }
        @{ Case = 'overnight end'; Html = $form + ($table -f ($start + $end.Replace('10:', '32:'))); Allowed = 'none' }
        @{ Case = 'regular punch layout'; Html = $form + '<div id="logs-table"><div><table><thead><tr><th>打刻区分</th><th>時刻</th><th>打刻方法</th><th>打刻場所</th><th>打刻備考等</th><th>修正・削除・取下げ</th></tr></thead>' +
            '<tbody><tr><td>出勤</td><td>08:00<br/></td><td>PC</td><td></td><td>退勤</td><td><form>-<br/><span>通信中</span><a>修正</a><a>削除</a></form></td></tr></tbody></table></div></div>'; Allowed = 'work_end' }
        @{ Case = 'nested content and entities'; Html = $form + ($table -f $start.Replace('出勤','<span>出&#x52e4;</span>').Replace('承認済み','<div><input name="x"value="a">承認済み</div>')); Allowed = 'work_end' }
        @{ Case = 'quoted tag in a cell attribute'; Html = $form + ($table -f $start.Replace('<td>08:', '<td title="1 > 0 </td>">08:')); Allowed = 'work_end' }
        @{ Case = 'decoy lists'; Html = $form + "<!--$empty--><script>$empty</script><style>$empty</style>" + ($table -f $start); Allowed = 'work_end' }
        @{ Case = 'attribute pretending to be a list'; Html = $form + '<span title=''<div id="logs-table">''></span>' + ($table -f $start); Allowed = 'work_end' }
        @{ Case = 'duplicate time heading'; Html = $form + ($table.Replace('打刻区分','時刻') -f $start) }
        @{ Case = 'split strikethrough'; Html = $form + ($table -f $deleted.Replace('10:00','10</s><s>:00')) }
        @{ Case = 'missing table end'; Html = $form + ($table.Replace('</table>','') -f $start) }
        @{ Case = 'nested table'; Html = $form + ($table -f $start.Replace('出勤','<table><tr><td>出勤</td></tr></table>')) }
        @{ Case = 'unfinished final row'; Html = $form + ($table -f ($start + '<tr><td>10:00</td><td>退勤</td><td>-</td>')) }
        @{ Case = 'fake empty marker'; Html = $form + $empty.Replace('class=', 'title=') }
        @{ Case = 'adjacent list attribute'; Html = $form + ($table.Replace('id=', 'class="list"id=') -f $start); Allowed = 'work_end' }
        @{ Case = 'strike tag inside a quoted attribute'; Html = $form + ($table -f $start.Replace('08:00','<span title="<s>">08:00</span>')); Allowed = 'work_end' }
        @{ Case = 'comment before table'; Html = $form + ($table.Replace('<table>','<!-- heading --><table>') -f $start); Allowed = 'work_end' }
        @{ Case = 'two tables inside one list'; Html = $form + ($table.Replace('</table>', '</table><table></table>') -f $start) }
        @{ Case = 'first ID wins'; Html = $form + ($table.Replace('id="logs-table"', 'id="logs-table" id="other"') -f $start); Allowed = 'work_end' }
        @{ Case = 'first class wins'; Html = $form + $empty.Replace('jbc-text-muted"', 'jbc-text-muted" class="other"'); Allowed = 'work_start' }
        @{ Case = 'second class cannot mark an empty list'; Html = $form + $empty.Replace('class=', 'class="other" class=') }
        @{ Case = 'encoded duplicate list after unrelated markup'; Html = $form + $empty + '<input value="x"><br>' + $empty.Replace('logs-table', 'logs&#45;table') }
        @{ Case = 'incomplete list wrapper'; Html = $form + ($table.Replace('</div></div>', '</div>') -f $start) }
        @{ Case = 'missing cell end'; Html = $form + ($table -f $start.Replace('出勤</td>', '出勤')) }
        @{ Case = 'unclosed presentation tag'; Html = $form + ($table -f $start.Replace('出勤','<span>出勤')); Allowed = 'work_end' }
        @{ Case = 'duplicate list ID attribute'; Html = $form + ($table.Replace('id=', 'id="other" id=') -f $start) }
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
