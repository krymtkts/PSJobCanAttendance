# Changelog

This changelog follows the [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) format.

## [Unreleased]

## [1.5.0] - 2026-12-29

### Added

- Select dates by week of the month with `Get-DaysInWeek`. Weeks start on Sunday by default or on Monday with `-StartOnMonday`.
- Generate paired break punches with `New-JobCanAttendanceRestRecord`. Specify an end time or use `-DurationMinutes`.
- Generate workday punches with `New-JobCanAttendanceWorkdayRecord`. Start, end, and one break are optional. Use a range or `-RestDurationMinutes` for the break.

### Changed

- `Get-DaysInMonth` now ignores the time of day in `-ExcludeDates`.

## [1.4.0] - 2026-12-25

### Added

- Remove individual punches with `Remove-JobCanAttendance`. Preview the target with `-WhatIf`.
- Omit `-AditGroupId` for work and break punches and attendance edits when JobCan offers a single group.
- Show the submitted group ID in success messages for punches and attendance edits.

### Changed

- Use a shared HTML parser for attendance sheets, punch history, sign-in, punches, and attendance edits.
- Stop reading attendance sheets if a table is incomplete, even after a valid attendance table.

### Fixed

- Fix attendance sheet and punch history parsing after importing the module from another directory in the same session.
- Export `Send-JobCanBeginningRest` and `Send-JobCanFinishingRest` after module import.
- Ignore deleted attendance edits when checking whether you can punch in, out or take a break.
- Ignore tag-like text in HTML attributes when reading punch history. Stop before punching if the history contains more than one table or an unrecognized empty state.
- Ignore commented inputs and handle `>` inside quoted attributes when reading form fields.
- Ignore markup inside quoted attributes on attendance sheets and read dates only from links.

## [1.3.0] - 2026-12-23

### Added

- Use `-Quiet` to hide progress, success and skipped punch messages in attendance commands.
- Use `-AfterMidnight` to assign a punch to the previous workday.
- The module checks whether the first request with a cached session returns the sign-in page. If so, it signs in again once and retries that request. JobCan may ask for an OTP. The module does not resubmit punches or edits.

### Changed

- Attendance edits use the punch date by default.
- Reuse the signed-in session across commands in the same module instance.
- Check daily punch history before clocking in or out. Clock in again after a recorded clock-out.
- Stop work punches if the history is unclear or contains a future clock-in or clock-out.
- Check daily punch history before starting or ending a break.
- Skip break punches during scheduled breaks. Stop if the punch history is unclear.
- Stop batch edits at the first unconfirmed result.

### Fixed

- Keep session details, request bodies and OTP provider code out of verbose output.
- Fix missing records in `Get-JobCanAttendance`, including holidays and shifts in progress.
- Prevent duplicate clock-outs even when the attendance sheet still shows a shift in progress.
- Send the correct punch token even when a group option follows it on the same line. Stop before sending if the token is missing or ambiguous.
- Send the correct form token when JobCan requests a one-time password.
- Allow sign-in to continue when JobCan skips the one-time password prompt.
- Read the token and IDs from the attendance edit form. Stop before submitting if the form or its fields are missing or ambiguous.
- Wait for JobCan to confirm a punch or edit before reporting success.

## [1.2.0] - 2025-03-02

### Changed

- Use 30-hour notation for clock-outs and breaks before 06:00.
- Accept `Hour` and `Minute` from pipeline input in `New-JobCanAttendanceRecord`.

## [1.1.0] - 2024-12-21

### Added

- Support Windows PowerShell 5.1.
- Add commands to list dates in a month and create attendance records for batch edits.

## [1.0.2] - 2023-08-12

### Changed

- Display attendance times without forcing a locale.

## [1.0.1] - 2022-11-05

### Fixed

- Remove stray debug output.

## [1.0.0] - 2022-11-04

### Added

- Record clock-ins and clock-outs, edit punches, and list attendance.

---

[Unreleased]: https://github.com/krymtkts/PSJobCanAttendance/compare/v1.5.0...main
[1.5.0]: https://github.com/krymtkts/PSJobCanAttendance/compare/v1.4.0...v1.5.0
[1.4.0]: https://github.com/krymtkts/PSJobCanAttendance/compare/v1.3.0...v1.4.0
[1.3.0]: https://github.com/krymtkts/PSJobCanAttendance/compare/v1.2.0...v1.3.0
[1.2.0]: https://github.com/krymtkts/PSJobCanAttendance/compare/v1.1.0...v1.2.0
[1.1.0]: https://github.com/krymtkts/PSJobCanAttendance/compare/v1.0.2...v1.1.0
[1.0.2]: https://github.com/krymtkts/PSJobCanAttendance/compare/v1.0.1...v1.0.2
[1.0.1]: https://github.com/krymtkts/PSJobCanAttendance/compare/v1.0.0...v1.0.1
[1.0.0]: https://github.com/krymtkts/PSJobCanAttendance/tree/v1.0.0
