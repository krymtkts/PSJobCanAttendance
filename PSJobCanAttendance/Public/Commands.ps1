function Set-JobCanAuthentication {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [PSCredential] $Credential
    )

    if (-not $Credential) {
        $message = 'Please provide your JobCan user and password.'
        $message = $message + "These credential is being cached into $script:JCCredentialPath. To clear caching, call Clear-JobCanAuthentication."
        $Credential = Get-Credential -Message $message
    }
    $store = @{
        EmailOrStaffCode = $Credential.UserName;
        Password = $Credential.Password | ConvertFrom-SecureString;
    }

    if ($PSCmdlet.ShouldProcess($script:JCCredentialPath)) {
        $script:JCCredential = [JCCredentialStore]::new(
            $Credential.UserName, $Credential.Password)
        $script:MySession = $null
        New-Item -Path $script:JCCredentialPath -Force | Out-Null
        $store | ConvertTo-Json -Compress | Set-Content -Path $script:JCCredentialPath -Force
    }
}

function Clear-JobCanAuthentication {
    [CmdletBinding(SupportsShouldProcess)]
    param(
    )

    if (!$PSCmdlet.ShouldProcess($script:JCCredentialPath)) {
        return
    }
    $script:MySession = $null
    $script:JCCredential = $null
    Remove-Item -Path $script:JCCredentialPath -Force -ErrorAction SilentlyContinue
}

function Set-JobCanOtpProvider {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [scriptblock]
        $OtpProvider
    )
    if ($PSCmdlet.ShouldProcess('JobCan OTP provider')) {
        $script:OtpProvider = $OtpProvider
    }
}

function Clear-JobCanOtpProvider {
    [CmdletBinding()]
    param()
    $script:OtpProvider = $null
}

function Send-JobCanBeginningWork {
    [CmdletBinding()]
    param (
        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]
        $AditGroupId,
        [switch] $Quiet
    )
    begin {
        Write-JobCanMessage 'try to begin work.' -Quiet:$Quiet
    }

    process {
        Restore-JobCanAuthentication
        $allowReauthentication = $null -ne $script:MySession
        Connect-JobCanCloudAttendance -Quiet:$Quiet
        $Recordable = Test-CanRecord work_start -AllowReauthentication:$allowReauthentication -Quiet:$Quiet
        if ($Recordable) {
            Send-TimeRecord -TimeRecordEvent work_start -AditGroupId $AditGroupId -Quiet:$Quiet
        }
    }

    end {
        if ($Recordable) {
            Write-JobCanMessage 'began work!! 😪' -Quiet:$Quiet
        }
        else {
            Write-JobCanMessage "Cannot record. It's already begun. 😅" -Quiet:$Quiet
        }
    }
}

function Send-JobCanFinishingWork {
    [CmdletBinding()]
    param (
        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]
        $AditGroupId,
        [switch] $Quiet
    )
    begin {
        Write-JobCanMessage 'try to finish work.' -Quiet:$Quiet
    }

    process {
        Restore-JobCanAuthentication
        $allowReauthentication = $null -ne $script:MySession
        Connect-JobCanCloudAttendance -Quiet:$Quiet
        $Recordable = Test-CanRecord work_end -AllowReauthentication:$allowReauthentication -Quiet:$Quiet
        if ($Recordable) {
            Send-TimeRecord -TimeRecordEvent work_end -AditGroupId $AditGroupId -Quiet:$Quiet
        }
    }

    end {
        if ($Recordable) {
            Write-JobCanMessage 'finished work!! 🍻' -Quiet:$Quiet
        }
        else {
            Write-JobCanMessage 'Cannot record. It was already over. 😅' -Quiet:$Quiet
        }
    }
}

function Send-JobCanBeginningRest {
    [CmdletBinding()]
    param (
        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]
        $AditGroupId,
        [switch] $Quiet
    )
    begin {
        Write-JobCanMessage 'try to begin rest.' -Quiet:$Quiet
    }

    process {
        Restore-JobCanAuthentication
        $allowReauthentication = $null -ne $script:MySession
        Connect-JobCanCloudAttendance -Quiet:$Quiet
        $Recordable = Test-CanRecord rest_start -AllowReauthentication:$allowReauthentication -Quiet:$Quiet
        if ($Recordable) {
            Send-TimeRecord -TimeRecordEvent rest_start -AditGroupId $AditGroupId -Quiet:$Quiet
        }
    }

    end {
        if ($Recordable) {
            Write-JobCanMessage 'began rest!! 😪' -Quiet:$Quiet
        }
        else {
            Write-JobCanMessage 'Cannot record. A break cannot start now. 😅' -Quiet:$Quiet
        }
    }
}

function Send-JobCanFinishingRest {
    [CmdletBinding()]
    param (
        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]
        $AditGroupId,
        [switch] $Quiet
    )
    begin {
        Write-JobCanMessage 'try to finish rest.' -Quiet:$Quiet
    }

    process {
        Restore-JobCanAuthentication
        $allowReauthentication = $null -ne $script:MySession
        Connect-JobCanCloudAttendance -Quiet:$Quiet
        $Recordable = Test-CanRecord rest_end -AllowReauthentication:$allowReauthentication -Quiet:$Quiet
        if ($Recordable) {
            Send-TimeRecord -TimeRecordEvent rest_end -AditGroupId $AditGroupId -Quiet:$Quiet
        }
    }

    end {
        if ($Recordable) {
            Write-JobCanMessage 'finished rest!! 😭' -Quiet:$Quiet
        }
        else {
            Write-JobCanMessage 'Cannot record. A break cannot end now. 😅' -Quiet:$Quiet
        }
    }
}

function Edit-JobCanAttendance {
    [CmdletBinding()]
    param (
        [Parameter(Mandatory,
            ValueFromPipelineByPropertyName)]
        [ValidateSet('work_start', 'work_end', 'rest_start', 'rest_end')]
        $TimeRecordEvent,
        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]
        $AditGroupId,
        [Parameter(Mandatory,
            Position = 0,
            ValueFromPipeline,
            ValueFromPipelineByPropertyName
        )]
        [ValidateNotNullOrEmpty()]
        [DateTime[]]
        $RecordTime,
        [Parameter()]
        [string]
        $Notice = '',
        [Parameter(ValueFromPipelineByPropertyName)]
        [switch]
        $AfterMidnight,
        [switch] $Quiet
    )
    begin {
        Write-JobCanMessage 'start editing.' -Quiet:$Quiet
        Restore-JobCanAuthentication
        $allowReauthentication = $null -ne $script:MySession
        Connect-JobCanCloudAttendance -Quiet:$Quiet
        $Params = @{
            AditGroupId = $AditGroupId
            Notice = $Notice
        }
    }

    process {
        $RecordTime | ForEach-Object { [PSCustomObject]@{
                TimeRecordEvent = $TimeRecordEvent
                RecordTime = $_
                AfterMidnight = [bool]$AfterMidnight
            }
        } | Edit-TimeRecord @Params -AllowReauthentication:$allowReauthentication -Quiet:$Quiet
        $allowReauthentication = $false
        $Completed = $true
    }

    end {
        if ($Completed) {
            Write-JobCanMessage 'editing completed!! 👍' -Quiet:$Quiet
        }
    }
}

function Remove-JobCanAttendance {
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param(
        [Parameter(Mandatory, ValueFromPipelineByPropertyName)]
        [ValidateSet('work_start', 'work_end', 'rest_start', 'rest_end')]
        [string] $TimeRecordEvent,
        [Parameter(Mandatory, Position = 0, ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [ValidateNotNullOrEmpty()]
        [datetime[]] $RecordTime,
        [Parameter(ValueFromPipelineByPropertyName)]
        [switch] $AfterMidnight,
        [switch] $Quiet
    )

    begin {
        Write-JobCanMessage 'start removing time records.' -Quiet:$Quiet
        if ($WhatIfPreference -and !$script:JCCredential -and !(Test-Path -LiteralPath $script:JCCredentialPath)) {
            throw 'Set JobCan credentials with Set-JobCanAuthentication before using -WhatIf.'
        }
        Restore-JobCanAuthentication
        $allowReauthentication = $null -ne $script:MySession
        Connect-JobCanCloudAttendance -Quiet:$Quiet
        $events = @{ work_start = '出勤'; work_end = '退勤'; rest_start = '休憩開始'; rest_end = '休憩終了' }
        $batch = @{ Completed = $false; Skipped = $false }
    }
    process {
        $RecordTime | ForEach-Object {
            $stamp = ConvertTo-AttendanceEditDateTime -RecordTime $_ -AfterMidnight:$AfterMidnight
            $date = [datetime]::new($stamp.Year, $stamp.Month, $stamp.Day)
            $time = $stamp.Time.Insert(2, ':')
            $target = '{0} {1} {2}' -f $TimeRecordEvent, $date.ToString('yyyy-MM-dd', [cultureinfo]::InvariantCulture), $time
            $uri = 'https://ssl.jobcan.jp/employee/adit/modify/?year={0}&month={1}&day={2}' -f $stamp.Year, $stamp.Month, $stamp.Day
            $content = Get-AttendancePage -Uri $uri -AllowReauthentication:$allowReauthentication -Quiet:$Quiet
            $allowReauthentication = $false
            try {
                $body = Get-RemovalRequestBody -Content $content -Date $date -Time $time -Event $events[$TimeRecordEvent]
            }
            catch {
                throw "Cannot identify a single removable time record. $target"
            }
            if (!$PSCmdlet.ShouldProcess($target, 'Remove time record')) {
                $batch.Skipped = $true
                return
            }

            $request = @{
                Method = 'Post'
                Uri = 'https://ssl.jobcan.jp/employee/adit/delete/'
                WebSession = $script:MySession
                MaximumRedirection = 0
                Body = $body
            }
            $failure = "Could not confirm removal of $target. Check history before retrying."
            $result = Invoke-AttendanceSubmission -Request $request -FailureMessage $failure -PassThru
            try {
                $confirmed = Test-RemovalResult -Result $result -Body $body -Time $time
            }
            catch {
                throw $failure
            }
            if (!$confirmed) {
                throw $failure
            }
            Write-JobCanMessage "Succeed to remove time record. $target" -Quiet:$Quiet
            $batch.Completed = $true
        }
    }
    end {
        if ($batch.Completed -and !$batch.Skipped) {
            Write-JobCanMessage 'removal completed!! 👍' -Quiet:$Quiet
        }
    }
}

function Get-JobCanAttendance {
    [CmdletBinding()]
    [OutputType([PSCustomObject[]])]
    param (
        [Parameter(
            Position = 0,
            ValueFromPipeline
        )]
        [DateTime]
        $Date,
        [switch] $Quiet
    )

    begin {
        Write-JobCanMessage 'try to get attendances.' -Quiet:$Quiet
        Restore-JobCanAuthentication
        $allowReauthentication = $null -ne $script:MySession
        Connect-JobCanCloudAttendance -Quiet:$Quiet
        if (-not $Date) {
            $Date = Get-Date
        }
    }

    process {
        $Records = Get-AttendanceRecord -Date $Date -AllowReauthentication:$allowReauthentication -Quiet:$Quiet
        $allowReauthentication = $false
        $Result = @()
        $Records.Keys | Sort-Object | ForEach-Object {
            $Result += [PSCustomObject]@{
                Date = $_.ToString('yyyy-MM-dd')
                Start = $Records[$_].Start
                End = $Records[$_].End
                Status = $Records[$_].Status
            }
        } -End { $Result }
    }
}

# NOTE: Utility functions.

function Get-DaysInMonth {
    [CmdletBinding()]
    param(
        [Parameter(
            Position = 0,
            ValueFromPipeline
        )]
        [ValidateNotNull()]
        [datetime]
        $Date = (Get-Date),
        [Parameter()]
        [ValidateNotNull()]
        [datetime[]]$ExcludeDates = @(),
        [Parameter()]
        [ValidateNotNull()]
        [int[]]$ExcludeWeekDays = @(0, 6),
        [Parameter()]
        [ValidateNotNull()]
        [System.Globalization.Calendar]$Calendar = [System.Globalization.CultureInfo]::InvariantCulture.Calendar
    )
    begin {
        $excluded = @($ExcludeDates | ForEach-Object { $_.Date })
    }
    process {
        $daysInMonth = $Calendar.GetDaysInMonth($Date.Year, $Date.Month)
        1..$daysInMonth | ForEach-Object {
            [datetime]::new($Date.Year, $Date.Month, $_)
        } | Where-Object {
            ($_.Date -notin $excluded) -and ($_.DayOfWeek -notin $ExcludeWeekDays)
        }
    }
}

function Get-DaysInWeek {
    [CmdletBinding()]
    param(
        [Parameter(
            Position = 0,
            ValueFromPipeline
        )]
        [ValidateNotNull()]
        [datetime]
        $Date = (Get-Date),
        [Parameter(Mandatory)]
        [ValidateRange(1, 6)]
        [int]$Week,
        [Parameter()]
        [switch]$StartOnMonday,
        [Parameter()]
        [ValidateNotNull()]
        [datetime[]]$ExcludeDates = @(),
        [Parameter()]
        [ValidateNotNull()]
        [int[]]$ExcludeWeekDays = @(0, 6),
        [Parameter()]
        [ValidateNotNull()]
        [System.Globalization.Calendar]$Calendar = [System.Globalization.CultureInfo]::InvariantCulture.Calendar
    )
    process {
        $firstOfMonth = [datetime]::new($Date.Year, $Date.Month, 1)
        $weekStart = if ($StartOnMonday) { [DayOfWeek]::Monday } else { [DayOfWeek]::Sunday }
        $offset = ([int]$firstOfMonth.DayOfWeek - [int]$weekStart + 7) % 7
        $daysInMonth = $Calendar.GetDaysInMonth($Date.Year, $Date.Month)
        $lastWeek = [math]::Ceiling(($offset + $daysInMonth) / 7)
        if ($Week -gt $lastWeek) {
            $month = $firstOfMonth.ToString('yyyy-MM', [cultureinfo]::InvariantCulture)
            throw "Week $Week is out of range for $month. With weeks starting on $weekStart, the last week is $lastWeek."
        }

        $firstDay = 1 - $offset + 7 * ($Week - 1)
        Get-DaysInMonth -Date $Date -ExcludeDates $ExcludeDates -ExcludeWeekDays $ExcludeWeekDays -Calendar $Calendar |
            Where-Object { $_.Day -ge $firstDay -and $_.Day -lt ($firstDay + 7) }
    }
}

#pragma warning disable PSUseShouldProcessForStateChangingFunctions
function New-JobCanAttendanceRecord {
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'No state changing operation.')]
    param (
        [Parameter(Mandatory,
            ValueFromPipelineByPropertyName)]
        [ValidateSet('work_start', 'work_end', 'rest_start', 'rest_end')]
        [string]
        $TimeRecordEvent,
        [Parameter(Mandatory,
            Position = 0,
            ValueFromPipeline,
            ValueFromPipelineByPropertyName
        )]
        [ValidateNotNull()]
        [datetime]
        $Date,
        [Parameter(
            ValueFromPipelineByPropertyName
        )]
        [ValidateNotNull()]
        [int]
        $Hour,
        [Parameter(
            ValueFromPipelineByPropertyName
        )]
        [ValidateNotNull()]
        [int]
        $Minute,
        [Parameter(ValueFromPipelineByPropertyName)]
        [switch]
        $AfterMidnight
    )
    process {
        # NOTE: use redundant syntax to support Windows PowerShell.
        $h = if ($Hour -ne $null) { $Hour } else { $Date.Hour }
        $m = if ($Minute -ne $null) { $Minute } else { $Date.Minute }
        [PSCustomObject]@{
            TimeRecordEvent = $TimeRecordEvent
            RecordTime = Get-Date -Date $Date -Hour $h -Minute $m -Second 0
            AfterMidnight = [bool]$AfterMidnight
        }
    }
}

function New-JobCanAttendanceRestRecord {
    [CmdletBinding(DefaultParameterSetName = 'Range')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'No state changing operation.')]
    param (
        [Parameter(Mandatory, Position = 0, ValueFromPipeline, ParameterSetName = 'Range')]
        [ValidateNotNull()]
        [hashtable]$Range,
        [Parameter(Mandatory, Position = 0, ValueFromPipeline, ParameterSetName = 'Duration')]
        [ValidateNotNull()]
        [datetime]$Start,
        [Parameter(Mandatory, ParameterSetName = 'Duration')]
        [ValidateRange(1, [int]::MaxValue)]
        [int]$DurationMinutes,
        [Parameter(ParameterSetName = 'Duration')]
        [ValidateRange(0, 23)]
        [int]$Hour,
        [Parameter(ParameterSetName = 'Duration')]
        [ValidateRange(0, 59)]
        [int]$Minute,
        [Parameter()]
        [switch]$AfterMidnight
    )
    process {
        if ($PSCmdlet.ParameterSetName -eq 'Range') {
            if (-not $Range['Start'] -or -not $Range['End']) {
                throw 'A rest range requires both Start and End.'
            }
            $startTime = Get-Date -Date $Range.Start -Second 0 -Millisecond 0
            $endTime = Get-Date -Date $Range.End -Second 0 -Millisecond 0
            if ($endTime -le $startTime) {
                throw 'The rest end must be later than the rest start.'
            }
        }
        else {
            $startHour = if ($PSBoundParameters.ContainsKey('Hour')) { $Hour } else { $Start.Hour }
            $startMinute = if ($PSBoundParameters.ContainsKey('Minute')) { $Minute } else { $Start.Minute }
            $startTime = Get-Date -Date $Start -Hour $startHour -Minute $startMinute -Second 0 -Millisecond 0
            $endTime = $startTime.AddMinutes($DurationMinutes)
        }

        # NOTE: Both punches must fit on the same 48-hour JobCan workday.
        $dayOffset = ($endTime.Date - $startTime.Date).Days
        if ($dayOffset -gt 1 -or ($AfterMidnight -and $dayOffset -eq 1)) {
            throw 'The rest end must be within the 48-hour workday.'
        }
        $startTime | New-JobCanAttendanceRecord -TimeRecordEvent rest_start -AfterMidnight:$AfterMidnight
        $endTime | New-JobCanAttendanceRecord -TimeRecordEvent rest_end -AfterMidnight:($AfterMidnight -or $dayOffset -eq 1)
    }
}

function New-JobCanAttendanceWorkdayRecord {
    [CmdletBinding(DefaultParameterSetName = 'NoRest')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'No state changing operation.')]
    param (
        [Parameter(Mandatory, Position = 0, ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [ValidateNotNull()]
        [datetime]$Date,
        [Parameter()]
        [ValidateRange(0, 47)]
        [int]$WorkStartHour,
        [Parameter()]
        [ValidateRange(0, 59)]
        [int]$WorkStartMinute,
        [Parameter()]
        [ValidateRange(0, 47)]
        [int]$WorkEndHour,
        [Parameter()]
        [ValidateRange(0, 59)]
        [int]$WorkEndMinute,
        [Parameter()]
        [ValidateRange(0, 47)]
        [int]$RestStartHour,
        [Parameter()]
        [ValidateRange(0, 59)]
        [int]$RestStartMinute,
        [Parameter(ParameterSetName = 'RestRange')]
        [ValidateRange(0, 47)]
        [int]$RestEndHour,
        [Parameter(ParameterSetName = 'RestRange')]
        [ValidateRange(0, 59)]
        [int]$RestEndMinute,
        [Parameter(ParameterSetName = 'RestDuration')]
        # NOTE: 48 hours in minutes.
        [ValidateRange(1, 2880)]
        [int]$RestDurationMinutes
    )
    process {
        $schedule = Resolve-JobCanAttendanceWorkdayRecord `
            -Date $Date `
            -ScheduleParameterSet $PSCmdlet.ParameterSetName `
            -BoundParameters $PSBoundParameters

        @(
            if ($null -ne $schedule.WorkStartTime) {
                $schedule.WorkStartTime | New-JobCanAttendanceRecord -TimeRecordEvent work_start -AfterMidnight:$schedule.WorkStartAfterMidnight
            }
            if ($null -ne $schedule.RestStartTime) {
                @{ Start = $schedule.RestStartTime; End = $schedule.RestEndTime } |
                    New-JobCanAttendanceRestRecord -AfterMidnight:$schedule.RestStartAfterMidnight
            }
            if ($null -ne $schedule.WorkEndTime) {
                $schedule.WorkEndTime | New-JobCanAttendanceRecord -TimeRecordEvent work_end -AfterMidnight:$schedule.WorkEndAfterMidnight
            }
        )
    }
}
#pragma warning restore PSUseShouldProcessForStateChangingFunctions
