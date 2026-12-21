param (
    [string] $ModuleManifestPath = (Join-Path $PSScriptRoot '../PSJobCanAttendance/PSJobCanAttendance.psd1')
)

BeforeAll {
    $module = Import-Module $ModuleManifestPath -Force -PassThru -ErrorAction Stop
    $table = @"
<table><thead><tr><th>日付</th><th>休日区分</th><th>シフト時間</th>
<th>出勤時刻</th><th>退勤時刻</th><th>勤怠状況</th></tr></thead><tbody>
<tr><td><a class="jbc-text-reset">02/27(金)</a><div><a href="?year=2026&amp;month=2&amp;day=27">Edit</a></div></td>
<td>公休</td><td></td><td></td><td></td><td><div><a><font>有</font></a></div></td></tr>
<tr><td><a href="?day=28&month=2&year=2026">02/28(土)</a></td>
<td></td><td>09:00～18:00</td><td><span>08:15</span></td><td>(勤務中)</td><td></td></tr>
</tbody><tfoot><tr><th colspan="2">合計</th></tr></tfoot></table>
"@
}

Describe 'Monthly attendance' {
    It 'keeps holidays, working shifts and the last day in the public output' {
        $rows = @(& $module {
            param($html)
            function Restore-JobCanAuthentication {}
            function Connect-JobCanCloudAttendance {}
            function Invoke-WebRequest([uri] $Uri) { @{ BaseResponse = @{ ResponseUri = [uri]$Uri }; Content = $html } }
            Get-JobCanAttendance -Date ([datetime]::new(2026, 2, 1)) 6>$null
        } $table)
        $rows.Count | Should -Be 2
        $rows[0].Date | Should -Be '2026-02-27'
        $rows[0].Status | Should -Be '有'
        $rows[0].Start | Should -BeNullOrEmpty
        $rows[1].Date | Should -Be '2026-02-28'
        $rows[1].Start | Should -Be '08:15'
        $rows[1].End | Should -BeNullOrEmpty
        $rows[1].PSObject.Properties.Name -join ',' | Should -Be 'Date,Start,End,Status'
    }

    It 'uses headings after reordering columns and adding another time column' {
        $html = @"
<table><tr><th>日付</th><th>日付</th></tr></table>
<table><tr><th>勤怠状況</th><th>退勤<br>時刻</th><th>休憩時間</th><th>日付</th><th> 出勤時刻 </th></tr>
<tr><td></td><td>30:15</td><td>01:00</td><td><a href='?year=2024&month=2&day=29'>2/29</a></td><td>22:30</td></tr></table>
"@
        $records = & $module { param($page) Find-AttendanceRecord $page } $html
        $record = $records[[datetime]::new(2024, 2, 29)]
        $record.Start | Should -Be '22:30'
        $record.End | Should -Be '30:15'
    }

    It 'rejects <Case> instead of returning partial or empty attendance' -ForEach @(
        @{ Case = 'login page'; From = ''; To = '<form>Login</form>' }
        @{ Case = 'missing column'; From = '退勤時刻'; To = 'Other' }
        @{ Case = 'duplicate heading'; From = '休日区分'; To = '出勤時刻' }
        @{ Case = 'missing cell'; From = '<td>公休</td>'; To = '' }
        @{ Case = 'invalid time'; From = '08:15'; To = '08:90' }
        @{ Case = 'unknown state'; From = '(勤務中)'; To = 'Unknown' }
        @{ Case = 'duplicate day'; From = 'day=28'; To = 'day=27' }
        @{ Case = 'inconsistent date'; From = '02/28'; To = '02/26' }
        @{ Case = 'impossible date'; From = 'day=28'; To = 'day=31' }
        @{ Case = 'working without a start'; From = '08:15'; To = '' }
        @{ Case = 'missing date'; From = 'day=28'; To = 'other=28' }
        @{ Case = 'ambiguous table'; From = ''; To = '' }
    ) {
        $html = switch ($Case) {
            'login page' { $To }
            'ambiguous table' { $table + $table }
            'duplicate day' { $table.Replace($From, $To).Replace('02/28', '02/27') }
            default { $table.Replace($From, $To) }
        }
        { & $module { param($page) Find-AttendanceRecord $page } $html } | Should -Throw '*attendance*'
    }
}
