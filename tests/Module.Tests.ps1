param (
    [string] $ModuleManifestPath = (Join-Path $PSScriptRoot '../PSJobCanAttendance/PSJobCanAttendance.psd1')
)

BeforeAll {
    $module = Import-Module $ModuleManifestPath -Force -PassThru -ErrorAction Stop
}

Describe 'Module layout' {
    It 'exports the existing public commands' {
        $expected = @(
            'Clear-JobCanAuthentication'
            'Clear-JobCanOtpProvider'
            'Edit-JobCanAttendance'
            'Get-DaysInMonth'
            'Get-DaysInWeek'
            'Get-JobCanAttendance'
            'New-JobCanAttendanceRecord'
            'New-JobCanAttendanceRestRecord'
            'New-JobCanAttendanceWorkdayRecord'
            'Remove-JobCanAttendance'
            'Send-JobCanBeginningRest'
            'Send-JobCanBeginningWork'
            'Send-JobCanFinishingRest'
            'Send-JobCanFinishingWork'
            'Set-JobCanAuthentication'
            'Set-JobCanOtpProvider'
        )
        ($module.ExportedCommands.Keys | Sort-Object) -join ',' | Should -BeExactly ($expected -join ',')
    }

    It 'routes <Command> to <Event> from outside the module' -ForEach @(
        @{ Command = 'Send-JobCanBeginningRest'; Event = 'rest_start' }
        @{ Command = 'Send-JobCanFinishingRest'; Event = 'rest_end' }
    ) {
        Mock Restore-JobCanAuthentication -ModuleName PSJobCanAttendance {}
        Mock Connect-JobCanCloudAttendance -ModuleName PSJobCanAttendance {}
        Mock Test-CanRecord -ModuleName PSJobCanAttendance { $true }
        Mock Send-TimeRecord -ModuleName PSJobCanAttendance { $TimeRecordEvent }

        & "PSJobCanAttendance\$Command" -Quiet | Should -BeExactly $Event
    }

    It 'loads the module and its functions from the requested directory' {
        $base = Split-Path -Parent (Resolve-Path -LiteralPath $ModuleManifestPath).ProviderPath
        $module.ModuleBase | Should -Be $base
        $prefix = $base + [IO.Path]::DirectorySeparatorChar
        $module.ExportedFunctions.Values | ForEach-Object {
            $_.ScriptBlock.File.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) | Should -BeTrue
        }
    }

    It 'parses attendance and punch rows after importing from a different directory' {
        $copy = Join-Path $TestDrive 'PSJobCanAttendance'
        Copy-Item -LiteralPath $module.ModuleBase -Destination $copy -Recurse
        $parse = {
            $table = Get-AttendanceTable '<table><tr><th>Date</th></tr></table>'
            $table[0].Cells[0]
            $html = '<div id="logs-table"><table>' +
                '<tr><th>打刻区分</th><th>時刻</th><th>修正・削除・取下げ</th></tr>' +
                '<tr><td>出勤</td><td>08:00</td><td></td></tr></table></div>'
            (Get-PunchHistoryRow -Content $html -IncludeActions).Time
        }
        (& $module $parse) -join ',' | Should -BeExactly 'Date,08:00'
        $other = Import-Module (Join-Path $copy 'PSJobCanAttendance.psd1') -Force -PassThru -Scope Local
        try {
            (& $other $parse) -join ',' | Should -BeExactly 'Date,08:00'
        }
        finally {
            Remove-Module $other
        }
    }
}
