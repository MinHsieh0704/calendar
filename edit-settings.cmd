@echo off
rem ------------------------------------------------------------------
rem 雙擊此檔即可開啟「行事曆設定」對話框，不必手動輸入 PowerShell 指令。
rem
rem -ExecutionPolicy Bypass：僅針對這一次執行放行，不會變更系統原則。
rem -NoProfile：略過使用者 PowerShell 設定檔，啟動更快也避免干擾。
rem %~dp0：解析此 .cmd 檔所在的資料夾，因此無論從哪裡執行都能找到腳本。
rem ------------------------------------------------------------------
chcp 65001 >nul

powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0edit-calendar-settings.ps1"

rem 成功時 PowerShell 回傳 0，本視窗直接關閉；失敗時保留視窗以便查看錯誤。
if errorlevel 1 (
    echo.
    echo 啟動失敗，錯誤代碼: %errorlevel%
    echo 請將上方訊息截圖回報。
    pause
)
