function Resolve-JobCanAttendanceWorkdayRecord {
    [OutputType([pscustomobject])]
    param (
        [Parameter(Mandatory)]
        [datetime]$Date,
        [Parameter(Mandatory)]
        [ValidateSet('NoRest', 'RestRange', 'RestDuration')]
        [string]$ScheduleParameterSet,
        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$BoundParameters
    )

    $hasRestRange = $ScheduleParameterSet -eq 'RestRange'
    $hasRest = $ScheduleParameterSet -ne 'NoRest'
    foreach ($timeName in @('WorkStart', 'WorkEnd', 'RestStart', 'RestEnd')) {
        $hourName = "${timeName}Hour"
        $minuteName = "${timeName}Minute"
        if (($BoundParameters.Keys -contains $hourName) -ne ($BoundParameters.Keys -contains $minuteName)) {
            throw "$hourName and $minuteName must be specified together."
        }
    }

    $hasWorkStart = $BoundParameters.Keys -contains 'WorkStartHour'
    $hasWorkEnd = $BoundParameters.Keys -contains 'WorkEndHour'
    $hasRestStart = $BoundParameters.Keys -contains 'RestStartHour'
    switch ($ScheduleParameterSet) {
        'NoRest' {
            if ($hasRestStart) {
                throw 'RestStartHour and RestStartMinute require RestEndHour and RestEndMinute or RestDurationMinutes.'
            }
        }
        'RestRange' {
            if (!$hasRestStart -or $BoundParameters.Keys -notcontains 'RestEndHour') {
                throw 'A rest range requires RestStartHour, RestStartMinute, RestEndHour, and RestEndMinute.'
            }
        }
        'RestDuration' {
            if (!$hasRestStart) {
                throw 'A rest duration requires RestStartHour and RestStartMinute.'
            }
        }
    }
    if (!$hasWorkStart -and !$hasWorkEnd -and !$hasRest) {
        throw 'At least one work start, work end, or rest time must be specified.'
    }

    # NOTE: JobCan allows 48-hour workday times; hours 24-47 are on the next calendar day.
    $workday = $Date.Date
    $workStartTime = if ($hasWorkStart) {
        $workday.AddHours($BoundParameters['WorkStartHour']).AddMinutes($BoundParameters['WorkStartMinute'])
    }
    $workEndTime = if ($hasWorkEnd) {
        $workday.AddHours($BoundParameters['WorkEndHour']).AddMinutes($BoundParameters['WorkEndMinute'])
    }
    $restStartTime = if ($hasRestStart) {
        $workday.AddHours($BoundParameters['RestStartHour']).AddMinutes($BoundParameters['RestStartMinute'])
    }
    $restEndTime = if ($hasRestRange) {
        $workday.AddHours($BoundParameters['RestEndHour']).AddMinutes($BoundParameters['RestEndMinute'])
    }
    elseif ($hasRest) {
        $restStartTime.AddMinutes($BoundParameters['RestDurationMinutes'])
    }
    if ($hasRest -and $restEndTime -le $restStartTime) {
        throw 'The rest end must be later than the rest start.'
    }
    if ($hasRest -and !$hasRestRange -and $restEndTime -ge $workday.AddDays(2)) {
        throw 'The rest end must be before 48:00 on the workday.'
    }
    if ($hasWorkStart -and $hasWorkEnd -and $workEndTime -le $workStartTime) {
        throw 'The work end must be later than the work start.'
    }
    if ($hasWorkStart -and $hasRestStart -and $restStartTime -le $workStartTime) {
        throw 'The rest start must be later than the work start.'
    }
    if ($hasWorkEnd -and $hasRestStart -and $restEndTime -ge $workEndTime) {
        throw 'The rest end must be earlier than the work end.'
    }

    [pscustomobject]@{
        WorkStartTime = $workStartTime
        WorkStartAfterMidnight = [bool]($hasWorkStart -and $BoundParameters['WorkStartHour'] -ge 24)
        RestStartTime = $restStartTime
        RestStartAfterMidnight = [bool]($hasRestStart -and $BoundParameters['RestStartHour'] -ge 24)
        RestEndTime = $restEndTime
        WorkEndTime = $workEndTime
        WorkEndAfterMidnight = [bool]($hasWorkEnd -and $BoundParameters['WorkEndHour'] -ge 24)
    }
}
