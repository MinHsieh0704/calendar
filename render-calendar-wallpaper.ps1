<#
.SYNOPSIS
    Render a monthly calendar (including saved events, each with its own color)
    and set it as the desktop wallpaper.

.DESCRIPTION
    Reads event data from a per-month JSON file (events-yyyy-MM.json, stored under
    the .\data subfolder next to this script) and draws a calendar grid image.
    If the rendered month matches the current real-world month, the image is
    also applied as the desktop wallpaper.

    Intended to be run:
      - once at logon (see register-scheduled-tasks.ps1)
      - once daily at 00:05 (see register-scheduled-tasks.ps1)
      - automatically after edit-calendar-settings.ps1 saves a change

.PARAMETER Month
    The month to render, as a DateTime. Defaults to today. Only the Year/Month
    portion is used.

.NOTES
    No third-party installer required - uses only built-in .NET Framework classes.
    Must be placed in the same folder as edit-calendar-settings.ps1.
#>

param(
    [DateTime]$Month = (Get-Date),
    [switch]$HideConsole
)

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# When launched hidden (double-click .cmd / scheduled task / background refresh),
# hide the console window this process inherited from cmd so no black box shows.
# A brief flash may remain while cmd + PowerShell start up. Manual/preview runs
# omit -HideConsole so their Write-Host output stays visible.
if ($HideConsole) {
    if (-not ('CalWidget.Win32Console' -as [type])) {
        Add-Type -Namespace CalWidget -Name Win32Console -MemberDefinition @"
[DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();
[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
"@
    }
    $__hwnd = [CalWidget.Win32Console]::GetConsoleWindow()
    if ($__hwnd -ne [IntPtr]::Zero) {
        [CalWidget.Win32Console]::ShowWindow($__hwnd, 0) | Out-Null  # 0 = SW_HIDE
    }
}

# Surface any terminating error as a popup. The .cmd launcher no longer keeps a
# console open (it would hang behind the now-hidden window), so this MessageBox
# is the sole error notification. Only terminating errors trigger it, matching the
# old `errorlevel 1` behavior; Write-Warning graceful-degradation paths stay silent.
trap {
    [System.Windows.Forms.MessageBox]::Show("月曆桌布更新失敗:`n`n$_", "桌面月曆", 'OK', 'Error') | Out-Null
    exit 1
}

# ------------------------------------------------------------------
# Shared configuration - must match edit-calendar-settings.ps1
# Data is stored in a "data" subfolder next to this script, not the user profile.
# ------------------------------------------------------------------
$DataFolder   = Join-Path $PSScriptRoot "data"
$ImagePath    = Join-Path $DataFolder "calendar_wallpaper.jpg"
$SettingsPath = Join-Path $DataFolder "settings.json"
# Base photo the calendar is composited over when backgroundColor is 'transparent'.
# It is a plain data file (never part of settings.json), written by the render
# auto-capture below and by the edit dialog's background-image picker.
$BaseWallpaperPath = Join-Path $DataFolder "base_wallpaper.img"

if (-not (Test-Path $DataFolder)) {
    New-Item -ItemType Directory -Path $DataFolder -Force | Out-Null
}

function Get-MonthFilePath([DateTime]$date) {
    $fileName = "events-{0:yyyy-MM}.json" -f $date
    return (Join-Path $DataFolder $fileName)
}

# Normalize a raw event entry (either a legacy plain string, or a {text,color} object)
# into a consistent PSCustomObject with text and color (hex string) properties.
function Normalize-EventItem($item) {
    if ($item -is [string]) {
        return [PSCustomObject]@{ text = $item; color = "#00BFFF" }
    }
    if ($item.PSObject.Properties.Name -contains 'text') {
        $color = "#00BFFF"
        if ($item.PSObject.Properties.Name -contains 'color' -and $item.color) {
            $color = $item.color
        }
        return [PSCustomObject]@{ text = [string]$item.text; color = $color }
    }
    return [PSCustomObject]@{ text = [string]$item; color = "#00BFFF" }
}

function Load-MonthEvents([DateTime]$date) {
    $path = Get-MonthFilePath $date
    if (-not (Test-Path $path)) { return @{} }
    try {
        $json = Get-Content -Path $path -Raw -Encoding UTF8
        if ([string]::IsNullOrWhiteSpace($json)) { return @{} }
        $obj = $json | ConvertFrom-Json
        $result = @{}
        foreach ($prop in $obj.PSObject.Properties) {
            $normalized = @()
            foreach ($rawItem in @($prop.Value)) {
                $normalized += (Normalize-EventItem $rawItem)
            }
            $result[$prop.Name] = $normalized
        }
        return $result
    } catch {
        Write-Warning "Failed to read $path, treating month as empty. Error: $_"
        return @{}
    }
}

# Load the pre-fetched Taiwan holiday table for the given month's year. Reads the
# offline data\holidays-yyyy.json produced by update-holidays.ps1 - this render script
# NEVER performs network I/O (the target machine is offline; a network call would just
# stall the logon task). Returns a hashtable keyed by yyyy-MM-dd whose values expose
# .isHoliday (bool) and .description (string). A missing/invalid file yields an empty
# table, so the render falls back to the plain weekend rule. Not shared with the edit
# script (render-only), so unlike the settings helpers it is not duplicated there.
function Load-Holidays([DateTime]$date) {
    $path = Join-Path $DataFolder ("holidays-{0:yyyy}.json" -f $date)
    if (-not (Test-Path $path)) { return @{} }
    try {
        $json = Get-Content -Path $path -Raw -Encoding UTF8
        if ([string]::IsNullOrWhiteSpace($json)) { return @{} }
        $arr = $json | ConvertFrom-Json
        $result = @{}
        foreach ($entry in @($arr)) {
            if (-not ($entry.PSObject.Properties.Name -contains 'date')) { continue }
            $raw = [string]$entry.date          # "YYYYMMDD"
            if ($raw.Length -ne 8) { continue }
            $key = "{0}-{1}-{2}" -f $raw.Substring(0,4), $raw.Substring(4,2), $raw.Substring(6,2)
            $desc = ""
            if ($entry.PSObject.Properties.Name -contains 'description') { $desc = [string]$entry.description }
            $isH = $false
            if ($entry.PSObject.Properties.Name -contains 'isHoliday') { $isH = [bool]$entry.isHoliday }
            $result[$key] = [PSCustomObject]@{ isHoliday = $isH; description = $desc }
        }
        return $result
    } catch {
        Write-Warning "Failed to read $path, holidays fall back to weekends only. Error: $_"
        return @{}
    }
}

# Convert a "#RRGGBB" hex string into a System.Drawing.Color. Falls back to
# DeepSkyBlue if the string is missing or malformed.
function Convert-HexToColor([string]$hex) {
    if ([string]::IsNullOrWhiteSpace($hex)) { return [System.Drawing.Color]::DeepSkyBlue }
    $clean = $hex.TrimStart('#')
    if ($clean.Length -ne 6) { return [System.Drawing.Color]::DeepSkyBlue }
    try {
        $r = [Convert]::ToInt32($clean.Substring(0,2), 16)
        $g = [Convert]::ToInt32($clean.Substring(2,2), 16)
        $b = [Convert]::ToInt32($clean.Substring(4,2), 16)
        return [System.Drawing.Color]::FromArgb($r, $g, $b)
    } catch {
        return [System.Drawing.Color]::DeepSkyBlue
    }
}

# True only for a well-formed "#RRGGBB" hex color string.
function Test-HexColor([string]$hex) {
    if ([string]::IsNullOrWhiteSpace($hex)) { return $false }
    return ($hex -match '^#[0-9A-Fa-f]{6}$')
}

# ------------------------------------------------------------------
# Wallpaper layout settings - scale and position of the calendar on the
# full-screen wallpaper. Stored in data/settings.json.
# NOTE: these settings helpers are DUPLICATED in edit-calendar-settings.ps1;
# keep both copies (schema, defaults, clamping) in sync, exactly like the
# event helpers above.
# ------------------------------------------------------------------
function Get-DefaultSettings {
    return [PSCustomObject]@{
        scalePercent    = 100      # 20-100; 100 = fill the screen (original behavior)
        hAnchor         = 'center' # left | center | right
        vAnchor         = 'middle' # top | middle | bottom
        offsetX         = 0        # pixels, added after anchoring
        offsetY         = 0        # pixels, added after anchoring
        backgroundColor = 'transparent' # 'transparent' = composite over the background photo; or #RRGGBB solid fill
        textColor       = '#FFFFFF'     # month/year title + day numbers
        focusColor      = '#FF4500'     # today's day number; highlight bar reuses this color at reduced alpha
        holidayColor    = '#E53935'     # holidays/weekends: day number + name label + highlight bar (reduced alpha)
    }
}

# Coerce a raw parsed-JSON object into a valid settings object, clamping the
# scale to 20-100 and falling back to defaults for any missing/invalid field.
function Normalize-Settings($raw) {
    $d = Get-DefaultSettings
    if ($null -eq $raw) { return $d }

    $scale = $d.scalePercent
    $n = 0
    if (($raw.PSObject.Properties.Name -contains 'scalePercent') -and `
        [int]::TryParse([string]$raw.scalePercent, [ref]$n)) { $scale = $n }
    if ($scale -lt 20)  { $scale = 20 }
    if ($scale -gt 100) { $scale = 100 }

    $h = [string]$raw.hAnchor
    if (@('left','center','right') -notcontains $h) { $h = $d.hAnchor }
    $v = [string]$raw.vAnchor
    if (@('top','middle','bottom') -notcontains $v) { $v = $d.vAnchor }

    $ox = $d.offsetX
    if (($raw.PSObject.Properties.Name -contains 'offsetX') -and `
        [int]::TryParse([string]$raw.offsetX, [ref]$n)) { $ox = $n }
    $oy = $d.offsetY
    if (($raw.PSObject.Properties.Name -contains 'offsetY') -and `
        [int]::TryParse([string]$raw.offsetY, [ref]$n)) { $oy = $n }

    # Background is either the literal 'transparent' or a #RRGGBB solid color.
    $bg = $d.backgroundColor
    if ($raw.PSObject.Properties.Name -contains 'backgroundColor') {
        $bgVal = [string]$raw.backgroundColor
        if ($bgVal -eq 'transparent' -or (Test-HexColor $bgVal)) { $bg = $bgVal }
    }
    $tc = $d.textColor
    if (($raw.PSObject.Properties.Name -contains 'textColor') -and (Test-HexColor ([string]$raw.textColor))) {
        $tc = [string]$raw.textColor
    }
    $fc = $d.focusColor
    if (($raw.PSObject.Properties.Name -contains 'focusColor') -and (Test-HexColor ([string]$raw.focusColor))) {
        $fc = [string]$raw.focusColor
    }
    $hc = $d.holidayColor
    if (($raw.PSObject.Properties.Name -contains 'holidayColor') -and (Test-HexColor ([string]$raw.holidayColor))) {
        $hc = [string]$raw.holidayColor
    }

    return [PSCustomObject]@{
        scalePercent    = $scale
        hAnchor         = $h
        vAnchor         = $v
        offsetX         = $ox
        offsetY         = $oy
        backgroundColor = $bg
        textColor       = $tc
        focusColor      = $fc
        holidayColor    = $hc
    }
}

function Load-Settings {
    if (-not (Test-Path $SettingsPath)) { return Get-DefaultSettings }
    try {
        $json = Get-Content -Path $SettingsPath -Raw -Encoding UTF8
        if ([string]::IsNullOrWhiteSpace($json)) { return Get-DefaultSettings }
        return Normalize-Settings ($json | ConvertFrom-Json)
    } catch {
        Write-Warning "Failed to read $SettingsPath, using default layout. Error: $_"
        return Get-DefaultSettings
    }
}

# When backgroundColor is 'transparent', the calendar is composited over a base
# photo (data/base_wallpaper.img). Auto-capture keeps that base in sync with the
# real desktop wallpaper: if the *current* wallpaper is a real image and not our
# own render, copy it aside. This writes only a data file, never settings.
function Update-BaseWallpaper {
    try {
        $wp = (Get-ItemProperty -Path 'HKCU:\Control Panel\Desktop' -Name WallPaper -ErrorAction Stop).WallPaper
        if ([string]::IsNullOrWhiteSpace($wp) -or -not (Test-Path -LiteralPath $wp)) { return }
        $wpFull = (Resolve-Path -LiteralPath $wp).Path
        $ours = if (Test-Path -LiteralPath $ImagePath) { (Resolve-Path -LiteralPath $ImagePath).Path } else { $ImagePath }
        if ($wpFull -ieq $ours) { return }  # never capture our own calendar render
        Copy-Item -LiteralPath $wpFull -Destination $BaseWallpaperPath -Force
    } catch {
        Write-Warning "擷取目前桌布作為背景失敗: $_"
    }
}

# ------------------------------------------------------------------
# Draw the calendar grid
# ------------------------------------------------------------------
$bounds = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
$width  = $bounds.Width
$height = $bounds.Height

$bitmap = New-Object System.Drawing.Bitmap $width, $height
$graphics = [System.Drawing.Graphics]::FromImage($bitmap)
$graphics.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
$graphics.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::ClearTypeGridFit

$events = Load-MonthEvents $Month
$settings = Load-Settings
$holidays = Load-Holidays $Month

# --- Background: a solid color, or (when 'transparent') the saved background
#     photo with the calendar composited on top. Drawn here in screen
#     coordinates, before the world transform below, so it always fills the whole
#     wallpaper regardless of the calendar's scale/position. ---
if ($settings.backgroundColor -eq 'transparent') {
    Update-BaseWallpaper
    $drewBase = $false
    if (Test-Path -LiteralPath $BaseWallpaperPath) {
        try {
            # Load via a memory stream so the file isn't left locked (the edit
            # dialog may overwrite base_wallpaper.img while a render is running).
            $baseBytes  = [System.IO.File]::ReadAllBytes($BaseWallpaperPath)
            $baseStream = New-Object System.IO.MemoryStream(,$baseBytes)
            $baseImg    = [System.Drawing.Image]::FromStream($baseStream)
            $graphics.DrawImage($baseImg, 0, 0, $width, $height)
            $baseImg.Dispose()
            $baseStream.Dispose()
            $drewBase = $true
        } catch {
            Write-Warning "載入背景圖片失敗,改用深色底: $_"
        }
    }
    if (-not $drewBase) {
        # No background photo yet (e.g. the current wallpaper is our own render):
        # fall back to the original dark fill so the output never looks broken.
        $graphics.Clear([System.Drawing.Color]::FromArgb(24,24,24))
    }
} else {
    $graphics.Clear((Convert-HexToColor $settings.backgroundColor))
}

$fontTitle    = New-Object System.Drawing.Font("Microsoft JhengHei", 54, [System.Drawing.FontStyle]::Bold)
$fontHeader   = New-Object System.Drawing.Font("Microsoft JhengHei", 22, [System.Drawing.FontStyle]::Bold)
$fontDay      = New-Object System.Drawing.Font("Microsoft JhengHei", 24)
$fontDayToday = New-Object System.Drawing.Font("Microsoft JhengHei", 24, [System.Drawing.FontStyle]::Bold)
$fontDayHoliday = New-Object System.Drawing.Font("Microsoft JhengHei", 24, [System.Drawing.FontStyle]::Bold)
$fontEvent    = New-Object System.Drawing.Font("Microsoft JhengHei", 12)

# Title + day-number text use the configurable text color; the weekday header
# (日 一 二 …) and the "+N 項" overflow line keep a fixed muted gray.
$brushText  = New-Object System.Drawing.SolidBrush((Convert-HexToColor $settings.textColor))
$brushGray  = New-Object System.Drawing.SolidBrush((Convert-HexToColor $settings.textColor))

# Today's focus color: drawn opaque for the day number, and reused at reduced
# alpha (80/255) for the highlight bar behind it - so the default #FF4500
# reproduces the original OrangeRed look.
$focusColor = Convert-HexToColor $settings.focusColor
$brushToday = New-Object System.Drawing.SolidBrush($focusColor)

$gridColor = [System.Drawing.Color]::FromArgb(60,60,60)
$penGrid = New-Object System.Drawing.Pen($gridColor, 1)

$todayHighlightColor = [System.Drawing.Color]::FromArgb(80, $focusColor.R, $focusColor.G, $focusColor.B)
$brushTodayHighlight = New-Object System.Drawing.SolidBrush($todayHighlightColor)

# Holiday focus color: the day number + name label are drawn opaque; the highlight bar
# behind the number reuses it at reduced alpha (80/255), mirroring the today treatment.
$holidayColor = Convert-HexToColor $settings.holidayColor
$brushHoliday = New-Object System.Drawing.SolidBrush($holidayColor)
$holidayHighlightColor = [System.Drawing.Color]::FromArgb(80, $holidayColor.R, $holidayColor.G, $holidayColor.B)
$brushHolidayHighlight = New-Object System.Drawing.SolidBrush($holidayHighlightColor)

# The calendar is laid out against a "native" canvas the size of the full
# screen (this reproduces the original full-screen layout). The world transform
# applied below then scales/positions the whole thing per the saved settings, so
# none of the layout math or per-cell drawing needs to know about scale/offset.
$canvasW = $width
$canvasH = $height

$marginX = 120
$marginTop = 100
$headerHeight = 90
$weekdayHeaderHeight = 50
$gridTop = $marginTop + $headerHeight + $weekdayHeaderHeight
$gridBottom = $canvasH - 80
$cols = 7
$rows = 6
$cellW = ($canvasW - 2 * $marginX) / $cols
$cellH = ($gridBottom - $gridTop) / $rows

# --- Apply the saved size/position. Everything drawn after this point uses
#     native canvas coordinates; TranslateTransform + ScaleTransform map them
#     onto the wallpaper. Defaults (100% / center / middle / 0,0) yield the
#     identity transform, i.e. the original full-screen output. ---
$scale = $settings.scalePercent / 100.0
$scaledW = $canvasW * $scale
$scaledH = $canvasH * $scale

switch ($settings.hAnchor) {
    'left'  { $posX = 0 }
    'right' { $posX = $width - $scaledW }
    default { $posX = ($width - $scaledW) / 2 }   # center
}
switch ($settings.vAnchor) {
    'top'    { $posY = 0 }
    'bottom' { $posY = $height - $scaledH }
    default  { $posY = ($height - $scaledH) / 2 }  # middle
}
$posX += $settings.offsetX
$posY += $settings.offsetY

$graphics.TranslateTransform([single]$posX, [single]$posY)
$graphics.ScaleTransform([single]$scale, [single]$scale)

# Use {0:%M} not {0:M}: a lone "M" is .NET's MonthDay pattern (e.g. "8月1日"),
# whereas "%M" is the numeric month.
$titleText = "{0:yyyy} 年 {0:%M} 月" -f $Month
$graphics.DrawString($titleText, $fontTitle, $brushText, $marginX, $marginTop)

$weekdays = @("日","一","二","三","四","五","六")
for ($c = 0; $c -lt 7; $c++) {
    $x = $marginX + $c * $cellW
    $y = $marginTop + $headerHeight
    $graphics.DrawString($weekdays[$c], $fontHeader, $brushGray, $x + 10, $y)
}

$firstDay = Get-Date -Year $Month.Year -Month $Month.Month -Day 1
$daysInMonth = [DateTime]::DaysInMonth($firstDay.Year, $firstDay.Month)
$startCol = [int]$firstDay.DayOfWeek
$today = Get-Date

for ($day = 1; $day -le $daysInMonth; $day++) {
    $index = $startCol + $day - 1
    $col = $index % 7
    # Use Floor, not [int] casting: [int] rounds to nearest (banker's rounding),
    # which would push index 4/5/6 into row 1 instead of row 0.
    $row = [int][math]::Floor($index / 7)

    $x = $marginX + $col * $cellW
    $y = $gridTop + $row * $cellH

    $graphics.DrawRectangle($penGrid, $x, $y, $cellW, $cellH)

    $dateKey = "{0:yyyy-MM-dd}" -f (Get-Date -Year $firstDay.Year -Month $firstDay.Month -Day $day)
    $isToday = ($today.Year -eq $firstDay.Year -and $today.Month -eq $firstDay.Month -and $today.Day -eq $day)

    # Holiday / weekend focus. When a holiday record exists, trust its isHoliday flag
    # (so a make-up workday 補班 on a Saturday is correctly NOT treated as a holiday);
    # only fall back to the plain weekend rule (col 0/6 = Sun/Sat) when no record is
    # available offline.
    $holidayRec = if ($holidays.ContainsKey($dateKey)) { $holidays[$dateKey] } else { $null }
    if ($holidayRec) {
        $isHolidayDay = [bool]$holidayRec.isHoliday
    } else {
        $isHolidayDay = ($col -eq 0 -or $col -eq 6)
    }

    # Today takes visual precedence over the holiday styling.
    if ($isToday) {
        $useFont = $fontDayToday; $useBrush = $brushToday
        $graphics.FillRectangle($brushTodayHighlight, $x, $y, $cellW, 40)
    } elseif ($isHolidayDay) {
        $useFont = $fontDayHoliday; $useBrush = $brushHoliday
        $graphics.FillRectangle($brushHolidayHighlight, $x, $y, $cellW, 40)
    } else {
        $useFont = $fontDay; $useBrush = $brushText
    }

    $graphics.DrawString("$day", $useFont, $useBrush, $x + 8, $y + 4)

    # Holiday name label (e.g. 春節, 國慶日). Only for real holidays with a description;
    # drawn as the first body line in the holiday color, pushing user events down one row.
    $bodyLine = 0
    if ($holidayRec -and $holidayRec.isHoliday -and -not [string]::IsNullOrWhiteSpace($holidayRec.description)) {
        $hname = [string]$holidayRec.description
        if ($hname.Length -gt 12) { $hname = $hname.Substring(0,12) + "…" }
        $graphics.DrawString($hname, $fontEvent, $brushHoliday, $x + 8, $y + 44)
        $bodyLine = 1
    }

    if ($events.ContainsKey($dateKey) -and $events[$dateKey].Count -gt 0) {
        $dayEvents = $events[$dateKey]
        # Keep the cell body to at most 3 lines total, reserving the holiday-name line.
        $maxLines = [Math]::Min(3 - $bodyLine, $dayEvents.Count)
        for ($i = 0; $i -lt $maxLines; $i++) {
            $eventItem = $dayEvents[$i]
            $text = [string]$eventItem.text
            if ($text.Length -gt 12) { $text = $text.Substring(0,12) + "…" }
            $eventColor = Convert-HexToColor $eventItem.color
            $eventBrush = New-Object System.Drawing.SolidBrush($eventColor)
            $ey = $y + 44 + (($i + $bodyLine) * 20)
            $graphics.DrawString("• $text", $fontEvent, $eventBrush, $x + 8, $ey)
            $eventBrush.Dispose()
        }
        if ($dayEvents.Count -gt $maxLines) {
            $ey = $y + 44 + (($maxLines + $bodyLine) * 20)
            $graphics.DrawString("+$($dayEvents.Count - $maxLines) 項", $fontEvent, $brushGray, $x + 8, $ey)
        }
    }
}

$bitmap.Save($ImagePath, [System.Drawing.Imaging.ImageFormat]::Jpeg)
$graphics.Dispose()
$bitmap.Dispose()

# ------------------------------------------------------------------
# Only apply as wallpaper if the rendered month is the current real month.
# Otherwise the image is still saved to disk (useful for previewing other months).
# ------------------------------------------------------------------
$isCurrentMonth = ($Month.Year -eq (Get-Date).Year -and $Month.Month -eq (Get-Date).Month)

if ($isCurrentMonth) {
    $wallpaperHelperSource = @"
using System;
using System.Runtime.InteropServices;
public class Wallpaper {
    [DllImport("user32.dll", CharSet = CharSet.Auto)]
    public static extern int SystemParametersInfo(int uAction, int uParam, string lpvParam, int fuWinIni);
}
"@
    Add-Type -TypeDefinition $wallpaperHelperSource -Language CSharp

    $SPI_SETDESKWALLPAPER = 0x0014
    $SPIF_UPDATEINIFILE = 0x01
    $SPIF_SENDCHANGE = 0x02

    [Wallpaper]::SystemParametersInfo($SPI_SETDESKWALLPAPER, 0, $ImagePath, ($SPIF_UPDATEINIFILE -bor $SPIF_SENDCHANGE)) | Out-Null
    Write-Host "桌布已更新: $ImagePath"
} else {
    Write-Host "已產生 $($Month.ToString('yyyy-MM')) 月曆圖片(非本月,未套用為桌布): $ImagePath"
}
