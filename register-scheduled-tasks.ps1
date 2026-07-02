<#
.SYNOPSIS
    Register Windows Scheduled Tasks that keep the calendar wallpaper up to date.

.DESCRIPTION
    Creates two per-user scheduled tasks (administrator rights are NOT required
    for tasks that run only when the current user is interactively logged on):
      1. DesktopCalendarWidget-Logon - runs render-calendar-wallpaper.ps1 once at logon
      2. DesktopCalendarWidget-Daily - runs render-calendar-wallpaper.ps1 daily at 00:05,
         so the "today" highlight moves forward automatically

    Both tasks call render-calendar-wallpaper.ps1 located in the same folder as this script.

.NOTES
    Uses the built-in ScheduledTasks PowerShell module (Windows 8/Server 2012 and later),
    no third-party software involved.

    Some corporate security baselines (e.g. CIS/STIG hardening) block standard users
    from creating scheduled tasks via Group Policy. If Register-ScheduledTask fails
    with an access-denied error, that is the cause - contact IT, or run this script
    manually each time instead of relying on scheduling.
#>

$RenderScript = Join-Path $PSScriptRoot "render-calendar-wallpaper.ps1"

if (-not (Test-Path $RenderScript)) {
    Write-Error "找不到 render-calendar-wallpaper.ps1,請確認此腳本與 render 腳本放在同一資料夾。"
    return
}

try {
    $action = New-ScheduledTaskAction -Execute "powershell.exe" `
        -Argument "-ExecutionPolicy Bypass -WindowStyle Hidden -File `"$RenderScript`" -HideConsole"

    $logonTrigger = New-ScheduledTaskTrigger -AtLogOn
    $dailyTrigger = New-ScheduledTaskTrigger -Daily -At "00:05"

    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable

    Register-ScheduledTask -TaskName "DesktopCalendarWidget-Logon" `
        -Action $action -Trigger $logonTrigger -Settings $settings `
        -Description "Render desktop calendar wallpaper at logon" -Force | Out-Null

    Register-ScheduledTask -TaskName "DesktopCalendarWidget-Daily" `
        -Action $action -Trigger $dailyTrigger -Settings $settings `
        -Description "Refresh desktop calendar wallpaper daily so the 'today' highlight moves" -Force | Out-Null

    Write-Host "已註冊排程工作:"
    Write-Host "  - DesktopCalendarWidget-Logon (登入時執行)"
    Write-Host "  - DesktopCalendarWidget-Daily (每日 00:05 執行)"
} catch {
    Write-Error "註冊排程工作失敗: $_"
    Write-Host "若錯誤訊息包含 Access is denied 或類似字樣,可能是公司政策限制一般使用者建立排程工作,請改為手動執行腳本,或聯絡 IT 確認權限。"
}
