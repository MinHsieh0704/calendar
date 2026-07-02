<#
.SYNOPSIS
    Remove the scheduled tasks created by register-scheduled-tasks.ps1.

.DESCRIPTION
    Deletes the "DesktopCalendarWidget-Logon" and "DesktopCalendarWidget-Daily"
    scheduled tasks if they exist. Safe to run even if the tasks were never
    registered (it will just report that they were not found).
#>

$taskNames = @("DesktopCalendarWidget-Logon", "DesktopCalendarWidget-Daily")

foreach ($name in $taskNames) {
    $existing = Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue
    if ($existing) {
        try {
            Unregister-ScheduledTask -TaskName $name -Confirm:$false
            Write-Host "已移除排程工作: $name"
        } catch {
            Write-Error "移除排程工作 $name 失敗: $_"
        }
    } else {
        Write-Host "找不到排程工作: $name (可能尚未註冊或已移除)"
    }
}
