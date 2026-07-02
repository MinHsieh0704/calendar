@echo off
rem ------------------------------------------------------------------
rem Double-click to redraw this month's calendar and apply it as the
rem desktop wallpaper. It renders and then exits. Only the current
rem month actually changes the wallpaper; other months just produce
rem the image file.
rem
rem   -ExecutionPolicy Bypass : allow THIS run only (no system change)
rem   -NoProfile              : skip the user's PowerShell profile
rem   %~dp0                   : this .cmd file's own folder, so it works
rem                             regardless of the current directory
rem
rem Keep this file ASCII-only: cmd.exe reads .cmd files in the console's
rem legacy code page, so non-ASCII (e.g. Chinese) bytes get mis-parsed
rem as commands on Big5/GBK systems. Chinese belongs in the .ps1 UI, not
rem here.
rem ------------------------------------------------------------------

powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0render-calendar-wallpaper.ps1"

rem On success PowerShell returns 0 and this window closes; on failure
rem keep the window open so the error stays readable.
if errorlevel 1 (
    echo.
    echo Render failed. Error level: %errorlevel%
    echo Please screenshot the message above and report it.
    pause
)
