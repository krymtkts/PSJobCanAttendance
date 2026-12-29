param (
    [string] $ModuleManifestPath = (Join-Path $PSScriptRoot '../PSJobCanAttendance/PSJobCanAttendance.psd1')
)

BeforeAll {
    Get-Module -Name PSJobCanAttendance | Remove-Module -Force
    Import-Module -Name $ModuleManifestPath -Force -ErrorAction Stop
}

Describe 'New-JobCanAttendanceWorkdayRecord' {
    It 'creates work start and work end records without a rest' {
        $date = [datetime]::new(2026, 12, 1, 12, 0, 0)
        $records = $date | New-JobCanAttendanceWorkdayRecord `
            -WorkStartHour 7 -WorkStartMinute 30 -WorkEndHour 17 -WorkEndMinute 0

        $records.TimeRecordEvent | Should -Be @('work_start', 'work_end')
        $records.RecordTime | Should -Be ([datetime[]]@('2026-12-01 07:30', '2026-12-01 17:00'))
        $records.AfterMidnight | Should -Be @($false, $false)
    }

    It 'creates only the supplied work start or work end' {
        $date = [datetime]'2026-12-01'
        $workStart = @($date | New-JobCanAttendanceWorkdayRecord -WorkStartHour 7 -WorkStartMinute 30)
        $workEnd = @($date | New-JobCanAttendanceWorkdayRecord -WorkEndHour 17 -WorkEndMinute 0)

        $workStart.Count | Should -Be 1
        $workStart[0].TimeRecordEvent | Should -BeExactly 'work_start'
        $workStart[0].RecordTime | Should -Be ([datetime]'2026-12-01 07:30')
        $workEnd.Count | Should -Be 1
        $workEnd[0].TimeRecordEvent | Should -BeExactly 'work_end'
        $workEnd[0].RecordTime | Should -Be ([datetime]'2026-12-01 17:00')
    }

    It 'keeps midnight as an explicitly supplied work start' {
        $date = [datetime]'2026-12-01'
        $records = @($date | New-JobCanAttendanceWorkdayRecord -WorkStartHour 0 -WorkStartMinute 0)

        $records.Count | Should -Be 1
        $records[0].RecordTime | Should -Be ([datetime]'2026-12-01 00:00')
        $records[0].AfterMidnight | Should -BeFalse
    }

    It 'creates the same daily schedule for each piped date with a fixed rest duration' {
        $dates = [datetime]::new(2026, 12, 1, 12, 0, 0), [datetime]::new(2026, 12, 2, 5, 0, 0)
        $records = $dates | New-JobCanAttendanceWorkdayRecord `
            -WorkStartHour 7 -WorkStartMinute 30 `
            -RestStartHour 12 -RestStartMinute 0 -RestDurationMinutes 60 `
            -WorkEndHour 17 -WorkEndMinute 0

        $records.TimeRecordEvent | Should -Be @(
            'work_start', 'rest_start', 'rest_end', 'work_end',
            'work_start', 'rest_start', 'rest_end', 'work_end'
        )
        $records.RecordTime | Should -Be ([datetime[]]@(
            '2026-12-01 07:30', '2026-12-01 12:00', '2026-12-01 13:00', '2026-12-01 17:00',
            '2026-12-02 07:30', '2026-12-02 12:00', '2026-12-02 13:00', '2026-12-02 17:00'
        ))
        $records.AfterMidnight | Should -Be @($false, $false, $false, $false, $false, $false, $false, $false)
    }

    It 'creates a rest range and work end across midnight' {
        $date = [datetime]'2026-12-31'
        $records = $date | New-JobCanAttendanceWorkdayRecord `
            -WorkStartHour 21 -WorkStartMinute 0 `
            -RestStartHour 22 -RestStartMinute 0 -RestEndHour 27 -RestEndMinute 0 `
            -WorkEndHour 28 -WorkEndMinute 0

        $records.TimeRecordEvent | Should -Be @('work_start', 'rest_start', 'rest_end', 'work_end')
        $records.RecordTime | Should -Be ([datetime[]]@(
            '2026-12-31 21:00', '2026-12-31 22:00', '2027-01-01 03:00', '2027-01-01 04:00'
        ))
        $records.AfterMidnight | Should -Be @($false, $false, $true, $true)
    }

    It 'assigns a rest starting at 27:00 to the previous workday' {
        $date = [datetime]'2026-12-31'
        $records = $date | New-JobCanAttendanceWorkdayRecord `
            -RestStartHour 27 -RestStartMinute 0 -RestDurationMinutes 60

        $records.TimeRecordEvent | Should -Be @('rest_start', 'rest_end')
        $records.RecordTime | Should -Be ([datetime[]]@('2027-01-01 03:00', '2027-01-01 04:00'))
        $records.AfterMidnight | Should -Be @($true, $true)
    }

    It 'rejects <Reason>' -TestCases @(
        @{ Reason = 'an empty schedule'; Parameters = @{} }
        @{ Reason = 'a work start with no minute'; Parameters = @{ WorkStartHour = 7 } }
        @{ Reason = 'a rest start with no range or duration'; Parameters = @{ RestStartHour = 12; RestStartMinute = 0 } }
        @{ Reason = 'a rest end with no rest start'; Parameters = @{ RestEndHour = 13; RestEndMinute = 0 } }
        @{ Reason = 'a duration with no rest start'; Parameters = @{ RestDurationMinutes = 60 } }
        @{ Reason = 'a reversed rest range'; Parameters = @{ RestStartHour = 12; RestStartMinute = 0; RestEndHour = 11; RestEndMinute = 0 } }
        @{ Reason = 'both rest input methods'; Parameters = @{ RestStartHour = 12; RestStartMinute = 0; RestEndHour = 13; RestEndMinute = 0; RestDurationMinutes = 60 } }
        @{ Reason = 'a work end before the work start'; Parameters = @{ WorkStartHour = 8; WorkStartMinute = 0; WorkEndHour = 7; WorkEndMinute = 59 } }
        @{ Reason = 'a rest before the work start'; Parameters = @{ WorkStartHour = 8; WorkStartMinute = 0; RestStartHour = 7; RestStartMinute = 0; RestDurationMinutes = 30 } }
        @{ Reason = 'a rest ending after the work end'; Parameters = @{ WorkStartHour = 8; WorkStartMinute = 0; RestStartHour = 12; RestStartMinute = 0; RestDurationMinutes = 60; WorkEndHour = 12; WorkEndMinute = 30 } }
        @{ Reason = 'an hour at 48:00'; Parameters = @{ WorkStartHour = 48; WorkStartMinute = 0 } }
        @{ Reason = 'a minute at 60'; Parameters = @{ WorkStartHour = 8; WorkStartMinute = 60 } }
        @{ Reason = 'a rest duration of zero'; Parameters = @{ RestStartHour = 12; RestStartMinute = 0; RestDurationMinutes = 0 } }
        @{ Reason = 'a rest duration over 48 hours'; Parameters = @{ RestStartHour = 0; RestStartMinute = 0; RestDurationMinutes = 2881 } }
        @{ Reason = 'a rest duration ending at 48:00'; Parameters = @{ RestStartHour = 47; RestStartMinute = 0; RestDurationMinutes = 60 } }
    ) {
        { New-JobCanAttendanceWorkdayRecord -Date ([datetime]'2026-12-01') @Parameters } | Should -Throw
    }

    It 'does not emit a work start when the rest range is invalid' {
        $records = [Collections.Generic.List[object]]::new()
        $date = [datetime]'2026-12-01'

        {
            $date | New-JobCanAttendanceWorkdayRecord `
                -WorkStartHour 7 -WorkStartMinute 30 `
                -RestStartHour 12 -RestStartMinute 0 -RestEndHour 11 -RestEndMinute 0 |
                ForEach-Object { $records.Add($_) }
        } | Should -Throw

        $records.Count | Should -Be 0
    }
}
