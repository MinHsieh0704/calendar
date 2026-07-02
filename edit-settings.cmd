@echo off
rem ------------------------------------------------------------------
rem Double-click to open the calendar settings dialog.
rem No PowerShell command to type, and the system-wide execution
rem policy is left unchanged.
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

rem -HideConsole makes the script hide this window on startup (brief flash only).
rem On failure the script pops up a MessageBox itself, so there is no errorlevel/
rem pause block here - a pause would hang invisibly behind the hidden window.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0edit-calendar-settings.ps1" -HideConsole
