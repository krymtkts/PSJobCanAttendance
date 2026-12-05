BeforeAll {
    Import-Module "$PSScriptRoot/../PSJobCanAttendance/PSJobCanAttendance.psd1" -ErrorAction Stop
}

Describe 'Get-DaysInMonth' {
    It 'excludes weekends and the supplied date while keeping leap day' {
        $days = @([datetime]::new(2024, 2, 1) | Get-DaysInMonth -ExcludeDates ([datetime]::new(2024, 2, 12)))

        $days.Count | Should -Be 20
        $days | Should -Not -Contain ([datetime]::new(2024, 2, 12))
        $days | Should -Contain ([datetime]::new(2024, 2, 29))
        @($days | Where-Object { $_.DayOfWeek -in 'Saturday', 'Sunday' }).Count | Should -Be 0
    }
}

Describe 'New-JobCanAttendanceRecord' {
    It 'uses the input hour and minute when they are omitted and clears seconds' {
        $date = [datetime]::new(2024, 2, 1, 8, 15, 23)
        $record = $date | New-JobCanAttendanceRecord -TimeRecordEvent work_start

        $record.TimeRecordEvent | Should -Be 'work_start'
        $record.RecordTime | Should -Be ([datetime]::new(2024, 2, 1, 8, 15, 0))
    }

    It 'uses the supplied hour and minute, including an explicit zero minute' {
        $date = [datetime]::new(2024, 2, 1, 8, 15, 23)
        $record = $date | New-JobCanAttendanceRecord -TimeRecordEvent rest_start -Hour 9 -Minute 0

        $record.TimeRecordEvent | Should -Be 'rest_start'
        $record.RecordTime | Should -Be ([datetime]::new(2024, 2, 1, 9, 0, 0))
    }
}

Describe 'ConvertTo-30HourSystemDateTime' {
    It 'keeps an early-morning clock-in on the same day' {
        InModuleScope PSJobCanAttendance {
            $result = ConvertTo-30HourSystemDateTime -RecordTime ([datetime]::new(2026, 11, 25, 2, 45, 0)) -TimeRecordEvent work_start

            [datetime]::new($result.Year, $result.Month, $result.Day) | Should -Be ([datetime]::new(2026, 11, 25))
            $result.Time | Should -Be '0245'
        }
    }

    It 'converts an early-morning break start to the previous day' {
        InModuleScope PSJobCanAttendance {
            $result = ConvertTo-30HourSystemDateTime -RecordTime ([datetime]::new(2026, 11, 25, 4, 0, 0)) -TimeRecordEvent rest_start

            [datetime]::new($result.Year, $result.Month, $result.Day) | Should -Be ([datetime]::new(2026, 11, 24))
            $result.Time | Should -Be '2800'
        }
    }

    It 'converts a 05:59 clock-out to 29:59 on the last day of the previous month' {
        InModuleScope PSJobCanAttendance {
            $result = ConvertTo-30HourSystemDateTime -RecordTime ([datetime]::new(2025, 3, 1, 5, 59, 0)) -TimeRecordEvent work_end

            [datetime]::new($result.Year, $result.Month, $result.Day) | Should -Be ([datetime]::new(2025, 2, 28))
            $result.Time | Should -Be '2959'
        }
    }

    It 'keeps a 06:00 clock-out on the same day' {
        InModuleScope PSJobCanAttendance {
            $result = ConvertTo-30HourSystemDateTime -RecordTime ([datetime]::new(2025, 3, 1, 6, 0, 0)) -TimeRecordEvent work_end

            [datetime]::new($result.Year, $result.Month, $result.Day) | Should -Be ([datetime]::new(2025, 3, 1))
            $result.Time | Should -Be '0600'
        }
    }
}

Describe 'New-AttendanceEditRequestBody' {
    It 'builds the complete POST body for a break start with notice <NoticeCase>' -TestCases @(
        @{ NoticeCase = 'provided'; Notice = 'Test notice' }
        @{ NoticeCase = 'empty'; Notice = '' }
    ) {
        InModuleScope PSJobCanAttendance -Parameters @{ ExpectedNotice = $Notice } {
            $params = @{
                RecordTime = [datetime]::new(2026, 11, 25, 4, 0, 0)
                TimeRecordEvent = 'rest_start'
                Token = 'test-token'
                ClientId = '12'
                EmployeeId = '34'
                AditGroupId = '10'
                Notice = $ExpectedNotice
            }
            $body = New-AttendanceEditRequestBody @params

            $body | Should -BeOfType ([hashtable])
            $body.Count | Should -Be 12
            $body['token'] | Should -BeExactly 'test-token'
            $body['year'] | Should -Be 2026
            $body['month'] | Should -Be 11
            $body['day'] | Should -Be 24
            $body['client_id'] | Should -BeExactly '12'
            $body['employee_id'] | Should -BeExactly '34'
            $body['adit_item'] | Should -BeExactly 'rest_start'
            $body['delete_minutes'] | Should -BeExactly ''
            $body['time'] | Should -BeExactly '2800'
            $body['group_id'] | Should -BeExactly '10'
            $body['notice'] | Should -BeExactly $ExpectedNotice
            $body['_'] | Should -BeExactly ''
        }
    }
}
