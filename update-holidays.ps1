<#
.SYNOPSIS
    Download Taiwan public-holiday data for a year (and the next year) into
    data\holidays-yyyy.json, so the offline render machine can highlight holidays.

.DESCRIPTION
    The render machine has no internet access, so holiday data is fetched HERE (on a
    connected machine) and the resulting data\holidays-yyyy.json files are shipped with
    the repo. render-calendar-wallpaper.ps1 only ever READS these files - it never
    performs any network I/O itself.

    Data source: TaiwanCalendar (per-year JSON of every day):
      https://cdn.jsdelivr.net/gh/ruyut/TaiwanCalendar/data/YYYY.json
    Each element: { date:"YYYYMMDD", week, isHoliday:bool, description }.
    isHoliday covers weekends + national/lunar holidays + substitute days; a make-up
    workday (補班) has isHoliday=false with description="補行上班".

.PARAMETER Year
    The year to fetch. Defaults to the current year. The following year is also
    fetched (it may not be published yet, in which case it is skipped with a warning).

.NOTES
    Run on a machine WITH internet. The generated JSON is stored under the data
    subfolder next to this script (same folder the other scripts use).
#>

param(
    [int]$Year = (Get-Date).Year
)

$DataFolder = Join-Path $PSScriptRoot "data"
if (-not (Test-Path $DataFolder)) {
    New-Item -ItemType Directory -Path $DataFolder -Force | Out-Null
}

$UrlTemplate = "https://cdn.jsdelivr.net/gh/ruyut/TaiwanCalendar/data/{0}.json"

# Fetch one year's data and save it verbatim (after a shape check). Returns $true on
# success. Any failure is reported via Write-Warning; the caller decides how fatal it is.
function Update-HolidayYear([int]$y) {
    $url  = $UrlTemplate -f $y
    $dest = Join-Path $DataFolder ("holidays-{0}.json" -f $y)
    try {
        # Windows PowerShell 5.1 may default to TLS 1.0/1.1; force TLS 1.2 for the CDN.
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $resp = Invoke-WebRequest -Uri $url -UseBasicParsing
        $json = $resp.Content

        # Validate before overwriting: must parse and look like the expected array.
        $parsed = $json | ConvertFrom-Json
        if ($null -eq $parsed -or @($parsed).Count -eq 0 -or `
            -not (@($parsed)[0].PSObject.Properties.Name -contains 'date')) {
            throw "回傳內容格式非預期(缺少 date 欄位)。"
        }

        # Write UTF-8 without BOM so Get-Content -Encoding UTF8 reads the Chinese
        # descriptions cleanly on the render side.
        [System.IO.File]::WriteAllText($dest, $json, (New-Object System.Text.UTF8Encoding($false)))
        Write-Host ("已更新 {0} 假日資料 ({1} 筆) -> {2}" -f $y, @($parsed).Count, $dest)
        return $true
    } catch {
        Write-Warning ("下載 {0} 假日資料失敗: {1}" -f $y, $_)
        return $false
    }
}

$okThis = Update-HolidayYear $Year
$okNext = Update-HolidayYear ($Year + 1)   # next year is often not published yet

if (-not $okThis) {
    # The current year is the one the render actually needs; fail loudly.
    Write-Warning ("當年 ({0}) 假日資料下載失敗,月曆將退回僅標示週末。" -f $Year)
    exit 1
}
if (-not $okNext) {
    Write-Warning ("次年 ({0}) 假日資料尚未發布或下載失敗,已略過(非錯誤)。" -f ($Year + 1))
}
exit 0
