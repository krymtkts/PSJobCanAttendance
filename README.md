# PSJobCanAttendance

[![PowerShell Gallery](https://img.shields.io/powershellgallery/v/PSJobCanAttendance)](https://www.powershellgallery.com/packages/PSJobCanAttendance)
[![PowerShell Gallery](https://img.shields.io/powershellgallery/dt/PSJobCanAttendance)](https://www.powershellgallery.com/packages/PSJobCanAttendance)
![CI status](https://github.com/krymtkts/PSJobCanAttendance/actions/workflows/ci.yml/badge.svg)
![Top Language](https://img.shields.io/github/languages/top/krymtkts/PSJobCanAttendance?color=%23b845fc)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](https://github.com/krymtkts/PSJobCanAttendance/blob/main/LICENSE)

PSJobCanAttendance は、ジョブカン勤怠管理を CLI で操作するための PowerShell module です。

[利用規約｜ジョブカン勤怠管理](https://jobcan.ne.jp/aup)

本ツールはスクレイピングにより各操作を実現しているので、ジョブカン勤怠管理それ自体の変更により、急に期待通りに動かなくなることがあり得ます。

PowerShell 7 と Windows PowerShell 5.1 で動作確認済みです。

(恐らく日本国内にしか少ない需要もないと思われるので日本語で書く)

## インストール

PowerShell Gallery から入手するか、 repository を clone するなどして直に手に入れることができます。
推奨は PowerShell Gallery です。

### PowerShell Gallery から入手する

[PowerShell Gallery | PSJobCanAttendance](https://www.powershellgallery.com/packages/PSJobCanAttendance/)

```powershell
# PowerShellGet 2.x
Install-Module -Name PSJobCanAttendance

# PowerShellGet 3.0
Install-PSResource -Name PSJobCanAttendance
```

### `Module` フォルダに配置する

この repository を PowerShell の `Module` フォルダ配下に clone してください。

`Module` フォルダは `$PSHOME\Modules` や `$HOME\Documents\PowerShell\Modules` 等です。

## できること

- 出勤・退勤の打刻
- 打刻修正
- 勤怠実績の一覧

## 使い方

```powershell
# はじめに接続情報を登録します
# ここで登録しなくても、ジョブカンにアクセスするコマンドを実行したときに、登録情報の入力が求められます
Set-JobCanAuthentication
# OTP を自動で取得するための設定
# op コマンド(1Password)を利用している場合の例
Set-JobCanOtpProvider -otpProvider {op item get $itemName --otp}

# 当月の勤怠実績を一覧します
Get-JobCanAttendance
# 指定した年月の勤怠実績を一覧します(日は無視されます)
# -Date option は datetime なので日付文字列からの暗黙的な変換を期待でき簡素に記述できます
Get-JobCanAttendance -Date '2022-08-01'
7,8 | % {Get-Date -Month $_} | Get-JobCanAttendance

# 打刻グループが 1 つの場合は、出退勤・休憩・打刻修正で -AditGroupId を省略できます
# グループを特定できない場合は送信せずに停止します。-AditGroupId で指定してください
Send-JobCanBeginningWork
# 複数のグループがある場合は ID を指定して退勤します
Send-JobCanFinishingWork -AditGroupId 10
# 出勤・退勤共に二重打刻の防止機能があります

# 時刻だけが異なる編集を一括登録できます
@(12..16;20..22) | %{Get-Date "2022-09-$($_) 08:15:00+0900"} | Edit-JobCanAttendance -TimeRecordEvent work_start -AditGroupId 10

# 時刻とイベントが異なる編集を一括登録できます
# 2024 年 12 月の土日と休暇(10 日と 30 日)を除き、出勤と休憩時間を登録します
# 提供されている utility function を組み合わせると実装が容易になります
# Get-DaysInMonth と Get-DaysInWeek は -ExcludeDates の時刻を無視し、年月日が一致する日を除外します
$ThisMonth = Get-Date '2024-12-01'
$Holidays = @(
    '2024-12-10'
    '2024-12-30'
) | Get-Date
# 打刻内容を日ごとに変える場合は ForEach-Object でレコードを組み立てます
$ThisMonth | Get-DaysInMonth -ExcludeDates $Holidays | ForEach-Object {
    $_ | New-JobCanAttendanceRecord -TimeRecordEvent work_start -Hour 8 -Minute 0
    $_ | New-JobCanAttendanceRestRecord -Hour 12 -Minute 0 -DurationMinutes 60
} | Edit-JobCanAttendance -AditGroupId 10 -Verbose

# 同じ出勤と昼休みを毎日記録する場合は、勤務日の打刻をまとめて生成できます
# WorkStart*、WorkEnd*、Rest* は個別に省略できます。休憩は 1 回までです
# 共通の退勤時刻を使う場合は -WorkEndHour と -WorkEndMinute も指定できます
# 休憩終了時刻を直接指定する場合は -RestDurationMinutes の代わりに -RestEndHour と -RestEndMinute を使います
# 翌日 03:00 の休憩終了は、勤務日からの経過時間で 27:00 と指定します
$ThisMonth | Get-DaysInMonth -ExcludeDates $Holidays |
    New-JobCanAttendanceWorkdayRecord `
        -WorkStartHour 8 -WorkStartMinute 0 `
        -RestStartHour 12 -RestStartMinute 0 -RestDurationMinutes 60 |
        Edit-JobCanAttendance -Verbose

# 退勤は週ごとに登録します
# 月の 1 日を含む週が第 1 週です。月をまたぐ週も指定した月の日付だけを返します
# 12 月の第 2 週から土日と休暇の 10 日を除き、9 日、11 日、12 日、13 日の 17 時に退勤を記録します
$ThisMonth | Get-DaysInWeek -Week 2 -ExcludeDates $Holidays |
    New-JobCanAttendanceRecord -TimeRecordEvent work_end -Hour 17 -Minute 0 |
    Edit-JobCanAttendance -AditGroupId 10 -Verbose

# -Week には 1 から 6 を指定します。存在しない週はエラーになり、全日が除外された週は何も返しません
# 2026 年 11 月 30 日は既定の日曜始まりでは第 5 週、月曜始まりでは第 6 週に含まれます
Get-Date '2026-11-01' | Get-DaysInWeek -Week 5
Get-Date '2026-11-01' | Get-DaysInWeek -Week 6 -StartOnMonday

# 休憩時間が日によって異なる場合は、開始と終了を 1 組ずつ指定します
@(
    @{ Start = '2026-12-01 04:00'; End = '2026-12-01 07:30' }
    @{ Start = '2026-12-02 10:15'; End = '2026-12-02 11:45' }
) | New-JobCanAttendanceRestRecord | Edit-JobCanAttendance -Verbose

# 休憩時間が同じ場合は、開始日時を並べて休憩の長さを分単位で指定します
# 12 月 30 日は 12:00 から 13:00 まで、31 日は 13:00 から 14:00 までの昼休みを登録します
@(
    '2026-12-30 12:00'
    '2026-12-31 13:00'
) | New-JobCanAttendanceRestRecord -DurationMinutes 60 | Edit-JobCanAttendance -Verbose

# PSJobCanAttendance はジョブカンの 48 時間表記の勤務時間に対応しています
# 12 月 31 日の 23:30 から 60 分休憩すると、終了は同じ勤務日の 24:30 になります
# -AfterMidnight を指定することで 2025-02-28 08:30 の退勤を 2025-02-27 32:30 として記録します
'2025-02-28 08:30' | Get-Date | Edit-JobCanAttendance -AditGroupId 10 -TimeRecordEvent work_end -AfterMidnight
```

`New-JobCanAttendanceWorkdayRecord` では、日付を基準に 0:00 から 47:59 までの時刻を指定します。
生成したレコードには勤務日を示す `AfterMidnight` が自動で付きます。
時刻の時と分は両方を指定します。出勤、退勤、休憩は個別に省略でき、すべて省略するとエラーになります。

打刻修正では、既定で打刻日時と同じ日付の勤務に記録します。
勤務が日付をまたいだ後の打刻を前日の勤務に付けるには、`-AfterMidnight` を指定します。
一括編集では、`New-JobCanAttendanceRecord -AfterMidnight` で打刻ごとに指定できます。
`New-JobCanAttendanceRestRecord` は休憩の開始と終了を同じ勤務日に記録します。
休憩開始が前日の勤務に属する場合は `-AfterMidnight` を指定します。休憩終了が勤務日の 48:00 以降になるとエラーになります。

### 打刻実績の削除

`Remove-JobCanAttendance` は勤務日、時刻（分単位）、打刻区分が一致する打刻を削除します。
まず `-WhatIf` で対象を確認してください。ログインして打刻履歴を取得しますが、削除は送信しません。

```powershell
$time = Get-Date '2025-01-15 18:00'
$time | Remove-JobCanAttendance -TimeRecordEvent work_end -WhatIf

# 表示された勤務日・時刻・区分を確認し、削除する場合だけ実行します
$time | Remove-JobCanAttendance -TimeRecordEvent work_end
```

打刻区分は `work_start`、`work_end`、`rest_start`、`rest_end` から選びます。
前日の勤務に属する深夜の打刻には、打刻修正と同じく `-AfterMidnight` を指定します。
削除対象を 1 件に絞れない場合や、削除操作がない場合は停止します。申請の取り下げには対応していません。

既定では削除前に確認を求めます。`-Quiet` を指定しても確認は残ります。`-Confirm:$false` で確認を省略できます。
複数の打刻を指定した場合、エラーが発生した時点で処理を終了します。削除済みの打刻は元に戻りません。
結果を確認できない場合は、再実行する前にジョブカンの打刻修正画面を確認してください。

### 出退勤の二重打刻防止

通常の出勤と退勤は、実行環境の当日に対応する打刻修正画面の履歴で判定します。
削除済みの記録と休憩を除き、最後の打刻が出勤なら退勤、退勤なら再出勤ができます。
出退勤の記録がない場合は出勤だけができます。
当日に未来の出退勤が登録されている場合は、どちらも送信しません。

打刻修正画面を読み取れない場合や、申請中などで打刻の状態を判断できない場合は、送信前にエラーで停止します。
日付をまたいだ後の打刻を前日の勤務に付ける場合は、上の打刻修正の例を参照してください。

### 休憩の打刻

`Send-JobCanBeginningRest` と `Send-JobCanFinishingRest` は、当日の打刻履歴から勤務中か、休憩中かを確認します。
開始済みの休憩に終了の記録がなければ、休憩終了だけを送信できます。
既存の打刻と同じ分には休憩を打刻できません。

例えば、12:00 から 13:00 の休憩を事前登録している場合、10:00 に別の休憩を開始して 10:15 に終了できます。
12:00 から 13:00 までは開始と終了のどちらも送信しません。次の休憩は 13:01 から開始できます。

申請中の打刻や履歴の不整合などで判定できない場合は、送信前にエラーで停止します。

### メッセージの表示

出勤簿の取得、出退勤や休憩の打刻、打刻修正で `-Quiet` を指定すると、進捗、成功、打刻できない場合のメッセージを非表示にします。
出勤簿のデータ、エラー、ワンタイムパスワードの入力要求は残ります。
打刻できなかった場合もメッセージが出ないため、無出力だけで成功を判断しないでください。

```powershell
# 通常のメッセージと出勤簿を表示する
Get-JobCanAttendance

# 出勤簿だけを取得する
Get-JobCanAttendance -Quiet

# 通常のメッセージを抑え、通信の診断情報と出勤簿を表示する
Get-JobCanAttendance -Quiet -Verbose
```

打刻・打刻修正の成功メッセージには、送信したグループ ID が `AditGroupId=10` の形式で表示されます。

上の一括修正例でも、`-Verbose` を指定すると処理の種類、HTTP メソッド、応答コードを表示します。
HTTP 200 だけでは打刻や修正が受理されたかどうかは分かりません。

### 接続情報の初期化

入力した接続情報は `$env:LOCALAPPDATA/krymtkts/PSJobCanAttendance/credential` に保存されます。
パスワードのみ [SecureString](https://learn.microsoft.com/ja-jp/powershell/module/microsoft.powershell.security/convertto-securestring?view=powershell-7.4#1) として保存されます。
保存された接続情報を初期化するには、以下のコマンドを実行します。

```powershell
# 接続情報の初期化
Clear-JobCanAuthentication
```
