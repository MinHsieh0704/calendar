@echo off
rem ------------------------------------------------------------------
rem Double-click ON A MACHINE WITH INTERNET to download this year's (and
rem next year's) Taiwan public-holiday table into data\holidays-YYYY.json.
rem The offline render machine only READS those files, so run this here and
rem then commit / ship the updated JSON to that machine.
rem
rem Unlike the other launchers this one stays visible and pauses, so you can
rem read the result (e.g. next year's data may not be published yet).
rem
rem Keep this file ASCII-only: cmd.exe reads .cmd files in the console's
rem legacy code page, so non-ASCII (e.g. Chinese) bytes get mis-parsed as
rem commands on Big5/GBK systems. Chinese belongs in the .ps1, not here.
rem ------------------------------------------------------------------
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0update-holidays.ps1"
pause
