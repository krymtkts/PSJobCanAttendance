param (
    [string] $ModuleManifestPath = (Join-Path $PSScriptRoot '../PSJobCanAttendance/PSJobCanAttendance.psd1')
)

BeforeAll {
    Get-Module -Name PSJobCanAttendance | Remove-Module -Force
    Import-Module -Name $ModuleManifestPath -Force -ErrorAction Stop
}

Describe 'Get-DaysInMonth' {
    It 'ignores exclusion times and duplicates across pipeline months' {
        $months = [datetime]::new(2024, 11, 1), [datetime]::new(2024, 12, 1)
        $holiday = [datetime]::new(2024, 12, 10)
        $excluded = $holiday.AddHours(12), $holiday.AddHours(18)
        $days = $months | Get-DaysInMonth -ExcludeDates $excluded -ExcludeWeekDays @()

        $days | Should -Be @($months | Get-DaysInMonth -ExcludeDates $holiday -ExcludeWeekDays @())
        $days | Should -Contain ([datetime]::new(2024, 11, 10))
        $days | Should -Not -Contain $holiday
    }

    It 'excludes weekends and the supplied date while keeping leap day' {
        $days = @([datetime]::new(2024, 2, 1) | Get-DaysInMonth -ExcludeDates ([datetime]::new(2024, 2, 12)))

        $days.Count | Should -Be 20
        $days | Should -Not -Contain ([datetime]::new(2024, 2, 12))
        $days | Should -Contain ([datetime]::new(2024, 2, 29))
        @($days | Where-Object { $_.DayOfWeek -in 'Saturday', 'Sunday' }).Count | Should -Be 0
    }
}

Describe 'Get-DaysInWeek' {
    It 'excludes the whole day when the supplied date includes a time' {
        $month = [datetime]::new(2024, 12, 1)
        $holiday = [datetime]::new(2024, 12, 10, 12, 0, 0)
        $days = $month | Get-DaysInWeek -Week 2 -ExcludeDates $holiday

        $days.Day | Should -Be @(9, 11, 12, 13)
    }

    It 'splits a Sunday-based week at the monthly cutoff for each pipeline input' {
        $months = [datetime]::new(2026, 11, 15), [datetime]::new(2026, 12, 15)
        $days = $months | Get-DaysInWeek -Week 1

        $expected = @(
            2..6 | ForEach-Object { [datetime]::new(2026, 11, $_) }
            1..4 | ForEach-Object { [datetime]::new(2026, 12, $_) }
        )
        $days | Should -Be $expected
        Get-DaysInWeek -Date $months[0] -Week 5 | Should -Be ([datetime]::new(2026, 11, 30))
    }

    It 'rejects week <Week> when <Month> ends in week <LastWeek> with weeks starting on <Start>' -TestCases @(
        @{ Month = '2026-11'; Week = 6; LastWeek = 5; Start = 'Sunday' }
        @{ Month = '2021-02'; Week = 5; LastWeek = 4; Start = 'Monday' }
    ) {
        $date = [datetime]::ParseExact($Month, 'yyyy-MM', [cultureinfo]::InvariantCulture)
        { $date | Get-DaysInWeek -Week $Week -StartOnMonday:($Start -eq 'Monday') } |
            Should -Throw "*Week $Week*$Month*$Start*$LastWeek*"
    }

    It 'counts a Sunday-only first week even when Sunday is excluded' {
        $month = [datetime]::new(2026, 11, 1)

        $month | Get-DaysInWeek -Week 1 -StartOnMonday | Should -BeNullOrEmpty
        $month | Get-DaysInWeek -Week 1 -StartOnMonday -ExcludeWeekDays @() | Should -Be $month
        $month | Get-DaysInWeek -Week 6 -StartOnMonday | Should -Be ([datetime]::new(2026, 11, 30))
    }

    It 'moves the week boundary from Sunday to Monday when weekends are included' {
        $month = [datetime]::new(2026, 12, 1)
        $sunday = $month | Get-DaysInWeek -Week 2 -ExcludeWeekDays @()
        $monday = $month | Get-DaysInWeek -Week 2 -ExcludeWeekDays @() -StartOnMonday

        $sunday.Day | Should -Be (6..12)
        $monday.Day | Should -Be (7..13)
    }

    It 'excludes holidays and custom weekdays without shifting the week' {
        $month = [datetime]::new(2026, 12, 1)
        $days = $month | Get-DaysInWeek -Week 2 -ExcludeDates $month.AddDays(7) -ExcludeWeekDays 0, 3

        $days.Day | Should -Be @(7, 10, 11, 12)
    }

    It 'reproduces the dates of a leap month in order with StartOnMonday=<Monday>' -TestCases @(
        @{ Monday = $false }
        @{ Monday = $true }
    ) {
        $month = [datetime]::new(2024, 2, 1)
        $holiday = [datetime]::new(2024, 2, 12)
        $days = foreach ($week in 1..5) {
            $month | Get-DaysInWeek -Week $week -StartOnMonday:$Monday -ExcludeDates $holiday
        }

        $days | Should -Be @($month | Get-DaysInMonth -ExcludeDates $holiday)
    }

    It 'rejects week <Week> outside the supported range' -TestCases @(
        @{ Week = 0 }
        @{ Week = 7 }
    ) {
        { Get-DaysInWeek -Week $Week } | Should -Throw
    }
}

Describe 'New-JobCanAttendanceRecord' {
    It 'uses the input hour and minute when they are omitted and clears seconds' {
        $date = [datetime]::new(2024, 2, 1, 8, 15, 23)
        $record = $date | New-JobCanAttendanceRecord -TimeRecordEvent work_start

        $record.TimeRecordEvent | Should -Be 'work_start'
        $record.RecordTime | Should -Be ([datetime]::new(2024, 2, 1, 8, 15, 0))
        $record.AfterMidnight | Should -BeFalse
    }

    It 'uses the supplied hour and minute, including an explicit zero minute' {
        $date = [datetime]::new(2024, 2, 1, 8, 15, 23)
        $record = $date | New-JobCanAttendanceRecord -TimeRecordEvent rest_start -Hour 9 -Minute 0

        $record.TimeRecordEvent | Should -Be 'rest_start'
        $record.RecordTime | Should -Be ([datetime]::new(2024, 2, 1, 9, 0, 0))
    }

    It 'preserves the previous-day flag without shifting the record time' {
        $date = [datetime]::new(2026, 11, 25, 4, 0, 0)
        $record = $date | New-JobCanAttendanceRecord -TimeRecordEvent rest_start -AfterMidnight

        $record.RecordTime | Should -Be $date
        $record.AfterMidnight | Should -BeTrue
    }
}

Describe 'New-JobCanAttendanceRestRecord' {
    It 'returns a start and end in input order for each range' {
        $records = @(
            @{ Start = '2026-12-01 04:00'; End = '2026-12-01 07:30' }
            @{ Start = '2026-12-02 10:15'; End = '2026-12-02 11:45' }
        ) | New-JobCanAttendanceRestRecord

        $records.TimeRecordEvent | Should -Be @('rest_start', 'rest_end', 'rest_start', 'rest_end')
        $records.RecordTime | Should -Be ([datetime[]]@(
            '2026-12-01 04:00', '2026-12-01 07:30', '2026-12-02 10:15', '2026-12-02 11:45'
        ))
        $records.AfterMidnight | Should -Be @($false, $false, $false, $false)
    }

    It 'adds the same duration to each start time' {
        $records = '2026-12-01 04:00', '2026-12-02 10:15' |
            New-JobCanAttendanceRestRecord -DurationMinutes 60

        $records.RecordTime | Should -Be ([datetime[]]@(
            '2026-12-01 04:00', '2026-12-01 05:00', '2026-12-02 10:15', '2026-12-02 11:15'
        ))
    }

    It 'sets the lunch start time before adding the duration for each working day' {
        $records = [datetime]'2026-12-01' | Get-DaysInWeek -Week 1 |
            New-JobCanAttendanceRestRecord -Hour 12 -Minute 0 -DurationMinutes 60

        $records.Count | Should -Be 8
        $records[0].RecordTime | Should -Be ([datetime]'2026-12-01 12:00')
        $records[-1].RecordTime | Should -Be ([datetime]'2026-12-04 13:00')
    }

    It 'assigns only the end to the previous workday when a break crosses midnight' {
        $range = @{ Start = '2026-12-31 23:30'; End = '2027-01-01 00:30' }
        $explicit = $range | New-JobCanAttendanceRestRecord
        $calculated = $range.Start | New-JobCanAttendanceRestRecord -DurationMinutes 60

        foreach ($pair in $explicit, $calculated) {
            $pair.TimeRecordEvent | Should -Be @('rest_start', 'rest_end')
            $pair.RecordTime | Should -Be ([datetime[]]@($range.Start, $range.End))
            $pair.AfterMidnight | Should -Be @($false, $true)
        }
    }

    It 'keeps both punches on the previous workday when requested' {
        $records = '2026-12-01 04:00' | New-JobCanAttendanceRestRecord -DurationMinutes 30 -AfterMidnight

        $records.RecordTime | Should -Be ([datetime[]]@('2026-12-01 04:00', '2026-12-01 04:30'))
        $records.AfterMidnight | Should -Be @($true, $true)
    }

    It 'rejects <Reason> before emitting either punch' -TestCases @(
        @{ Reason = 'a missing start'; Range = @{ End = '2026-12-01 12:00' } }
        @{ Reason = 'a missing end'; Range = @{ Start = '2026-12-01 12:00' } }
        @{ Reason = 'an invalid date'; Range = @{ Start = 'invalid'; End = '2026-12-01 13:00' } }
        @{ Reason = 'a reversed range'; Range = @{ Start = '2026-12-01 12:00'; End = '2026-12-01 11:00' } }
        @{ Reason = 'the same punch minute'; Range = @{ Start = '2026-12-01 12:00:01.100'; End = '2026-12-01 12:00:59.900' } }
        @{ Reason = 'a second midnight'; Range = @{ Start = '2026-12-01 23:30'; End = '2026-12-03 00:00' } }
    ) {
        $output = [Collections.Generic.List[object]]::new()
        { $Range | New-JobCanAttendanceRestRecord | ForEach-Object { $output.Add($_) } } | Should -Throw
        $output.Count | Should -Be 0
    }

    It 'rejects <Minutes> minutes' -TestCases @(@{ Minutes = 0 }, @{ Minutes = -1 }) {
        { New-JobCanAttendanceRestRecord -Start '2026-12-01' -DurationMinutes $Minutes } | Should -Throw
    }

    It 'rejects a break beyond the previous workday when AfterMidnight is set' {
        { '2026-12-01 23:30' | New-JobCanAttendanceRestRecord -AfterMidnight -DurationMinutes 30 } |
            Should -Throw '*48-hour*'
    }
}

Describe 'ConvertTo-AttendanceEditDateTime' {
    It 'keeps an early-morning time on the same day by default' {
        InModuleScope PSJobCanAttendance {
            $result = ConvertTo-AttendanceEditDateTime -RecordTime ([datetime]::new(2026, 11, 25, 4, 0, 0))

            [datetime]::new($result.Year, $result.Month, $result.Day) | Should -Be ([datetime]::new(2026, 11, 25))
            $result.Time | Should -Be '0400'
        }
    }

    It 'converts 05:59 to 29:59 on the last day of the previous month when requested' {
        InModuleScope PSJobCanAttendance {
            $result = ConvertTo-AttendanceEditDateTime -RecordTime ([datetime]::new(2025, 3, 1, 5, 59, 0)) -AfterMidnight

            [datetime]::new($result.Year, $result.Month, $result.Day) | Should -Be ([datetime]::new(2025, 2, 28))
            $result.Time | Should -Be '2959'
        }
    }

    It 'also honors an explicit previous day after 06:00' {
        InModuleScope PSJobCanAttendance {
            $result = ConvertTo-AttendanceEditDateTime -RecordTime ([datetime]::new(2025, 3, 1, 7, 30, 0)) -AfterMidnight

            [datetime]::new($result.Year, $result.Month, $result.Day) | Should -Be ([datetime]::new(2025, 2, 28))
            $result.Time | Should -Be '3130'
        }
    }
}

Describe 'New-AttendanceEditRequestBody' {
    It 'builds the complete POST body for a break start on <Workday>' -TestCases @(
        @{ Workday = 'the same day'; Notice = ''; AfterMidnight = $false; Day = 25; Time = '0400' }
        @{ Workday = 'the previous day'; Notice = 'Test notice'; AfterMidnight = $true; Day = 24; Time = '2800' }
    ) {
        InModuleScope PSJobCanAttendance -Parameters @{
            ExpectedNotice = $Notice
            AfterMidnight = $AfterMidnight
            ExpectedDay = $Day
            ExpectedTime = $Time
        } {
            $params = @{
                RecordTime = [datetime]::new(2026, 11, 25, 4, 0, 0)
                TimeRecordEvent = 'rest_start'
                Token = 'test-token'
                ClientId = '12'
                EmployeeId = '34'
                AditGroupId = '10'
                Notice = $ExpectedNotice
            }
            if ($AfterMidnight) {
                $params.AfterMidnight = $true
            }
            $body = New-AttendanceEditRequestBody @params

            $body | Should -BeOfType ([hashtable])
            $body.Count | Should -Be 12
            $body['token'] | Should -BeExactly 'test-token'
            $body['year'] | Should -Be 2026
            $body['month'] | Should -Be 11
            $body['day'] | Should -Be $ExpectedDay
            $body['client_id'] | Should -BeExactly '12'
            $body['employee_id'] | Should -BeExactly '34'
            $body['adit_item'] | Should -BeExactly 'rest_start'
            $body['delete_minutes'] | Should -BeExactly ''
            $body['time'] | Should -BeExactly $ExpectedTime
            $body['group_id'] | Should -BeExactly '10'
            $body['notice'] | Should -BeExactly $ExpectedNotice
            $body['_'] | Should -BeExactly ''
        }
    }
}
