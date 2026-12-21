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
    It 'returns no records with dropdown dates and a working indicator' {
        $records = & $module { param($html) Find-AttendanceRecord $html } $table
        $records.Count | Should -Be 0
    }
}
