param (
    [string] $ModuleManifestPath = (Join-Path $PSScriptRoot '../PSJobCanAttendance/PSJobCanAttendance.psd1')
)

BeforeAll {
    $module = Import-Module $ModuleManifestPath -Force -PassThru -ErrorAction Stop
}

Describe 'Attendance removal' {
    It 'exports a high impact command with built-in confirmation' {
        $command = $module.ExportedCommands['Remove-JobCanAttendance']
        $command.CmdletBinding | Should -BeTrue
        $command.ScriptBlock.Attributes[0].ConfirmImpact | Should -Be 'High'
        $command.Parameters.Keys | Should -Contain 'WhatIf'
        $command.Parameters.Keys | Should -Not -Contain 'Force'
    }

    It 'checks <Case> before reporting removal' -ForEach @(
        'work_start', 'work_end', 'rest_start', 'rest_end', 'overnight', 'quiet', 'whatif', 'same minute', 'deleted sibling', 'deleted edit sibling', 'removed edit', 'normal punch', 'changed script', 'button element' |
            ForEach-Object { @{ Case = $_; Stage = 'valid' } }
        'duplicate', 'deleted', 'missing', 'pending', 'no action', 'wrong label', 'outside form', 'aria disabled', 'class disabled', 'duplicate button', 'wrong form', 'wrong date', 'wrong time',
        'wrong employee', 'wrong token', 'duplicate field', 'bad id', 'wrong method', 'unknown type', 'no button', 'disabled', 'duplicate form', 'wrong first token', 'duplicate id' |
            ForEach-Object { @{ Case = $_; Stage = 'lookup' } }
        'offline', 'html', 'error', 'zero', 'missing table', 'pending response', 'unchanged', 'different id', 'different minute', 'different employee', 'remaining button', 'redirect' |
            ForEach-Object { @{ Case = $_; Stage = 'response' } }
        'array', 'pipeline' | ForEach-Object { @{ Case = $_; Stage = 'batch' } }
    ) {
        & $module {
            param($Case, $Stage)
            function Test-Path { $true }
            function Restore-JobCanAuthentication {}
            function Connect-JobCanCloudAttendance {}
            $events = @{ work_start = '出勤'; work_end = '退勤'; rest_start = '休憩開始'; rest_end = '休憩終了' }
            $event = if ($events.ContainsKey($Case)) { $Case } else { 'work_end' }
            $time = if ($Case -eq 'overnight') { '28:00' } else { '04:00' }
            $minutes = if ($Case -eq 'overnight') { 1680 } else { 240 }
            $date = [datetime]'2025-01-31 04:00'
            $gets = [Collections.Generic.List[string]]::new()
            $posts = [Collections.Generic.List[hashtable]]::new()
            function Invoke-WebRequest {
                [CmdletBinding()]
                param([uri] $Uri, $Method, $WebSession, $Body, $MaximumRedirection)
                $header = '<tr><th>打刻区分</th><th>時刻</th><th>修正・削除・取下げ</th></tr>'
                $fields = '<input name="token" value="test-token"><input name="year" value="2025"><input name="month" value="1">' +
                    '<input name="day" value="31"><input name="client_id" value="3"><input name="employee_id" value="4">'
                $edit = '<form method="POST" id="modifyForm" action="/employee/adit/insert">' + $fields + '</form>'
                $form = '<form id="logs-form-7" method="POST">' + $fields +
                    ('<input name="minutes" value="{0}"><input name="adit_id" value="55"><input name="type" value="m">' -f $minutes)
                $button = '<a id="delete-7_button">削除</a>'
                $row = "<tr><td>$($events[$event])</td><td>$time</td><td>${form}承認済み通信中修正$button</form></td></tr>"
                $deleted = "<tr><td></td><td><s>$time</s></td><td>$form-</form></td></tr>"
                if ($Method -eq 'Get') {
                    $gets.Add($Uri.AbsoluteUri)
                    switch ($Case) {
                        'normal punch' {
                            $row = $row.Replace('承認済み', '-').Replace('value="m"', 'value="a"')
                        }
                        'changed script' { $row = $row.Replace('<a ', '<a onclick="newAction()" ') }
                        'button element' { $row = $row.Replace($button, '<button id="delete-7_button"><span>削除</span></button>') }
                        'disabled' { $row = $row.Replace('<a ', '<a disabled ') }
                        'aria disabled' { $row = $row.Replace('<a ', '<a aria-disabled="true" ') }
                        'class disabled' { $row = $row.Replace('<a ', '<a class="btn disabled" ') }
                        'duplicate button' { $row = $row.Replace($button, $button + '<a id="delete-7_button"></a>') }
                        'outside form' { $row = $row.Replace($button + '</form>', '</form>' + $button) }
                        'wrong label' { $row = $row.Replace('修正', '').Replace('削除', '修正') }
                        'duplicate form' { $row = $row.Replace('退勤', '出勤').Replace('55', '56') + $row }
                        'duplicate id' { $row = $row.Replace('退勤', '出勤').Replace('form-7', 'form-8') + $row }
                        'wrong first token' { $edit = '<input name="token" value="other">' + $edit }
                        'duplicate' { $row += $row.Replace('55', '56') }
                        'deleted' { $row = $deleted }
                        'missing' { $row = $row.Replace('退勤', '出勤') }
                        'pending' { $row = $row.Replace('承認済み', '申請中') }
                        'no action' { $row = $row.Replace('delete-7_button', 'reject-7_button') }
                        'no button' { $row = $row.Replace($button, '') }
                        'wrong form' { $row = $row.Replace($button, $button.Replace('delete-7', 'delete-8')) }
                        'wrong date' { $row = $row.Replace('31', '30') }
                        'wrong time' { $row = $row.Replace('240', '241') }
                        'wrong employee' { $row = $row.Replace('value="4"', 'value="5"') }
                        'wrong token' { $row = $row.Replace('test-token', 'other') }
                        'duplicate field' { $row = $row.Replace('</form>', '<input name="adit_id" value="2"></form>') }
                        'bad id' { $row = $row.Replace('55', 'bad') }
                        'wrong method' { $row = $row.Replace('POST', 'GET') }
                        'unknown type' { $row = $row.Replace('value="m"', 'value="x"') }
                        'same minute' { $row = $row.Replace('退勤', '出勤').Replace('55', '56').Replace('form-7', 'form-8') + $row }
                        'deleted edit sibling' { $row = $deleted.Replace('55', '56').Replace('form-7', 'form-8').Replace('-</form>', '削除済み</form>') + $row }
                        'deleted sibling' { $row = $deleted.Replace('55', '56').Replace('form-7', 'form-8') + $row }
                    }
                    $html = $edit + '<div id="logs-table"><table>' + $header + $row + '</table></div>'
                    return @{ StatusCode = 200; BaseResponse = @{ ResponseUri = $Uri }; Content = $html }
                }
                $posts.Add(@{ Uri = $Uri.AbsoluteUri; Body = $Body; Method = $Method; Redirect = $MaximumRedirection })
                if ($Case -eq 'normal punch') { $deleted = $deleted.Replace('value="m"', 'value="a"') }
                $status = 200
                $result = @{ result = 1 }
                switch ($Case) {
                    'offline' { throw 'no connection' }
                    'html' { return @{ StatusCode = 200; Content = '<html>' } }
                    'redirect' { $status = 302 }
                    'error' { $result.error = 1 }
                    'zero' { $result.result = 0 }
                    'removed edit' { $deleted = $deleted.Replace('-</form>', '削除済み</form>') }
                    'unchanged' { $deleted = $row }
                    'pending response' { $deleted = $deleted.Replace('-</form>', '申請中</form>') }
                    'remaining button' { $deleted = $deleted.Replace('</form>', '<a id="delete-7_button"></a></form>') }
                    'different employee' { $deleted = $deleted.Replace('value="4"', 'value="5"') }
                    'different id' { $deleted = $deleted.Replace('55', '56') }
                    'different minute' { $deleted = $deleted.Replace('04:00', '04:01') }
                }
                if ($Case -ne 'missing table') { $result.log_table = "<table>$header$deleted</table>" }
                if ($Stage -eq 'batch' -and $posts.Count -eq 2) { $result.result = 0 }
                return @{ StatusCode = $status; Content = ($result | ConvertTo-Json -Compress) }
            }

            $options = @{ TimeRecordEvent = $event; Confirm = $false }
            if ($Case -eq 'whatif') { $options.WhatIf = $true }
            if ($Case -eq 'quiet') { $options.Quiet = $true }
            if ($Case -eq 'overnight') {
                $options.AfterMidnight = $true
                $date = $date.AddDays(1)
            }
            $messages = [Collections.Generic.List[string]]::new()
            $failure = $null
            try {
                & {
                    switch ($Case) {
                        'array' { Remove-JobCanAttendance -RecordTime ($date, $date, $date) @options }
                        'pipeline' { $date, $date, $date | Remove-JobCanAttendance @options }
                        default { Remove-JobCanAttendance $date @options }
                    }
                } 6>&1 | ForEach-Object { $messages.Add([string]$_) }
            }
            catch { $failure = $_.Exception.Message }
            $gets.Count | Should -Be (1 + [int]($Stage -eq 'batch'))
            $gets[0] | Should -Be 'https://ssl.jobcan.jp/employee/adit/modify/?year=2025&month=1&day=31'
            $messages -join ' ' | Should -Not -Match 'test-token'
            if ($Stage -eq 'valid') { $failure | Should -BeNullOrEmpty }
            else {
                $failure | Should -Not -BeNullOrEmpty
                $messages | Should -Not -Contain 'removal completed!! 👍'
            }
            if ($Stage -eq 'lookup' -or $Case -eq 'whatif') {
                $posts.Count | Should -Be 0
                $messages -join ' ' | Should -Not -Match 'Succeed to remove|removal completed'
                return
            }
            $posts.Count | Should -Be (1 + [int]($Stage -eq 'batch'))
            $posts[0].Method | Should -Be 'Post'
            $posts[0].Uri | Should -Be 'https://ssl.jobcan.jp/employee/adit/delete/'
            $posts[0].Redirect | Should -BeExactly 0
            $expected = @{ year = '2025'; month = '1'; day = '31'; minutes = "$minutes"; client_id = '3'; employee_id = '4'; token = 'test-token'; adit_id = '55'; type = 'm' }
            if ($Case -eq 'normal punch') { $expected.type = 'a' }
            $posts[0].Body.Count | Should -Be 9
            $expected.Keys | ForEach-Object { $posts[0].Body[$_] | Should -BeExactly $expected[$_] }
            if ($Case -eq 'quiet') { $messages.Count | Should -Be 0; return }
            @($messages -like 'Succeed to remove*').Count | Should -Be ([int]($Stage -ne 'response'))
            if ($Stage -eq 'valid') {
                $messages | Should -Contain "Succeed to remove time record. $event 2025-01-31 $time"
                $messages | Should -Contain 'removal completed!! 👍'
            }
            else { $failure | Should -Match 'Check history' }
        } $Case $Stage
    }
}
