param (
    [string] $ModuleManifestPath = (Join-Path $PSScriptRoot '../PSJobCanAttendance/PSJobCanAttendance.psd1')
)

BeforeAll {
    $module = Import-Module $ModuleManifestPath -Force -PassThru -ErrorAction Stop
}

Describe 'Attendance group selection' {
    It 'resolves the group for <Command> with <Case>' -ForEach @(
        'Send-JobCanBeginningWork', 'Send-JobCanFinishingWork', 'Send-JobCanBeginningRest', 'Send-JobCanFinishingRest', 'Edit-JobCanAttendance' | ForEach-Object {
            @{ Command = $_; Case = 'one option'; Expected = '42' }
        }
        'Send-JobCanBeginningWork', 'Edit-JobCanAttendance' | ForEach-Object {
            @{ Command = $_; Case = 'explicit'; Expected = '87' }
            @{ Command = $_; Case = 'quiet'; Expected = '42' }
            $target = $_
            if ($target -eq 'Edit-JobCanAttendance') {
                @{ Command = $target; Case = 'wrong name'; Expected = $null }
            }
            'multiple', 'missing', 'disabled', 'blank', 'duplicate', 'unclosed', 'empty', 'no value', 'disabled selector', 'nested', 'optgroup' | ForEach-Object {
                @{ Command = $target; Case = $_; Expected = $null }
            }
        }
    ) {
        & $module {
            param($Command, $Case, $Expected)
            function Restore-JobCanAuthentication {}
            function Connect-JobCanCloudAttendance {}
            function Test-CanRecord { $true }
            $reads = [Collections.Generic.List[string]]::new()
            $posts = [Collections.Generic.List[hashtable]]::new()
            function Invoke-AttendanceSubmission($Request) { $posts.Add($Request.Body) }
            function Get-AttendancePage($Uri) {
                $reads.Add($Uri)
                return $html
            }

            $edit = $Command -eq 'Edit-JobCanAttendance'
            $key = 'adit_group_id'
            $id = $key
            $params = @{ Quiet = $Case -eq 'quiet' }
            if ($edit) {
                $key = 'group_id'
                $id = 'group_id_value'
                $params.TimeRecordEvent = 'work_start'
                $params.RecordTime = [datetime]'2025-01-01', [datetime]'2025-01-02'
            }
            $options = '<option title="a > b" value="4&#50;">Group</option>'
            switch ($Case) {
                'explicit' { $params.AditGroupId = $Expected }
                'multiple' { $options += '<option selected value="55">Other</option>' }
                'disabled' { $options = '<option disabled value="42">' }
                'blank' { $options = '<option value=" ">' }
                'optgroup' { $options = '<optgroup>' + $options + '</optgroup>' }
                'nested' { $options = '<select>' + $options + '</select>' }
                'no value' { $options = '<option>Group</option>' }
                'empty' { $options = '' }
            }
            $select = '<select name="{0}" id="{1}"><!--<option value="1">-->{2}</select>' -f $key, $id, $options
            switch ($Case) {
                'wrong name' { $select = $select.Replace('name=', 'data-name=') }
                'disabled selector' { $select = $select.Replace('<select ', '<select disabled=disabled ') }
                'duplicate' { $select += $select }
                'missing' { $select = '' }
                'explicit' { $select = '' }
                'unclosed' { $select = $select.Replace('</select>', '') }
            }
            $html = '<input name="token" value="dummy">' + $select
            if ($edit) {
                $html = '<select id="group_id_value"><option value="88"></select>' +
                    '<form id="modifyForm" method="POST" action="/employee/adit/insert">' +
                    '<input name="client_id" value="1"><input name="employee_id" value="2">' + $html + '</form>'
            }
            if ($null -eq $Expected) {
                { & $Command @params 6>$null } | Should -Throw '*-AditGroupId*'
                $posts.Count | Should -Be 0
            }
            else {
                $messages = @(& $Command @params 6>&1)
                if ($params.Quiet) {
                    $messages.Count | Should -Be 0
                }
                else {
                    @($messages -like "Succeed to send time record.* AditGroupId=$Expected").Count | Should -Be $posts.Count
                }
                $posts.Count | Should -Be (1 + [int]$edit)
                $posts | ForEach-Object { $_[$key] | Should -BeExactly $Expected }
            }
            $reads.Count | Should -Be 1
        } $Command $Case $Expected
    }
}
