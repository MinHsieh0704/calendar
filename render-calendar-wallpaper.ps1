<#
.SYNOPSIS
    Render a three-month calendar (previous / current / next, each month with its
    own saved events, each event in its own color) and set it as the desktop
    wallpaper.

.DESCRIPTION
    Draws three month grids - the previous, current, and next month relative to
    -Month - placed into a 2x2 quadrant grid whose arrangement is chosen by the
    saved layoutMode (see the layout block). Every month shows its own events (read
    from the per-month events-yyyy-MM.json files under the .\data subfolder next to
    this script) and holiday/weekend styling; the current month is marked by a
    brighter title and by today's highlight. If the current month matches the
    real-world month, the image is also applied as the desktop wallpaper.

    Intended to be run:
      - once at logon (see register-scheduled-tasks.ps1)
      - once daily at 00:05 (see register-scheduled-tasks.ps1)
      - automatically after edit-calendar-settings.ps1 saves a change

.PARAMETER Month
    The center (current) month, as a DateTime. Defaults to today. Only the
    Year/Month portion is used; the previous and next months are derived from it.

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

# Make this process DPI-aware BEFORE reading PrimaryScreen.Bounds, so on a high-DPI
# display Bounds returns physical pixels instead of the scaled-down logical size.
# Without this, the bitmap is built smaller than the screen and Windows upscales it
# into the wallpaper -> blur. Harmless no-op on 100%-scaling machines.
if (-not ('CalWidget.Win32Dpi' -as [type])) {
    Add-Type -Namespace CalWidget -Name Win32Dpi -MemberDefinition @"
[DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
"@
}
[CalWidget.Win32Dpi]::SetProcessDPIAware() | Out-Null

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
$ImagePath    = Join-Path $DataFolder "calendar_wallpaper.png"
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

# Normalize a raw event entry (either a legacy plain string, or a {text,color,done}
# object) into a consistent PSCustomObject with text, color (hex string) and done
# (bool) properties. Legacy entries without 'done' default to not-done.
function Normalize-EventItem($item) {
    if ($item -is [string]) {
        return [PSCustomObject]@{ text = $item; color = "#00BFFF"; done = $false }
    }
    if ($item.PSObject.Properties.Name -contains 'text') {
        $color = "#00BFFF"
        if ($item.PSObject.Properties.Name -contains 'color' -and $item.color) {
            $color = $item.color
        }
        $done = $false
        if ($item.PSObject.Properties.Name -contains 'done') {
            $done = [bool]$item.done
        }
        return [PSCustomObject]@{ text = [string]$item.text; color = $color; done = $done }
    }
    return [PSCustomObject]@{ text = [string]$item; color = "#00BFFF"; done = $false }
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

# Per-day background colors for the given month. Reads data\day-colors-yyyy-MM.json,
# a flat { "yyyy-MM-dd": "#RRGGBB" } map, into a hashtable keyed by date. Malformed
# hex values are skipped; a missing file yields an empty table (no day gets a fill).
# NOTE: Get-DayColorsFilePath / Load-DayColors are DUPLICATED in
# edit-calendar-settings.ps1 (which also has the edit-only Save-DayColors); keep both
# copies in sync, exactly like the event and settings helpers.
function Get-DayColorsFilePath([DateTime]$date) {
    $fileName = "day-colors-{0:yyyy-MM}.json" -f $date
    return (Join-Path $DataFolder $fileName)
}

function Load-DayColors([DateTime]$date) {
    $path = Get-DayColorsFilePath $date
    if (-not (Test-Path $path)) { return @{} }
    try {
        $json = Get-Content -Path $path -Raw -Encoding UTF8
        if ([string]::IsNullOrWhiteSpace($json)) { return @{} }
        $obj = $json | ConvertFrom-Json
        $result = @{}
        foreach ($prop in $obj.PSObject.Properties) {
            $hex = [string]$prop.Value
            if (Test-HexColor $hex) { $result[$prop.Name] = $hex }
        }
        return $result
    } catch {
        Write-Warning "Failed to read $path, treating month as having no day colors. Error: $_"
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

# Convert a "#RRGGBB" or "#AARRGGBB" hex string into a System.Drawing.Color. A
# 6-digit string is fully opaque (alpha 255); an 8-digit string carries its own
# alpha as the leading AA (matching .NET's ARGB ordering). Falls back to DeepSkyBlue
# if the string is missing or malformed.
function Convert-HexToColor([string]$hex) {
    if ([string]::IsNullOrWhiteSpace($hex)) { return [System.Drawing.Color]::DeepSkyBlue }
    $clean = $hex.TrimStart('#')
    try {
        if ($clean.Length -eq 8) {
            $a = [Convert]::ToInt32($clean.Substring(0,2), 16)
            $r = [Convert]::ToInt32($clean.Substring(2,2), 16)
            $g = [Convert]::ToInt32($clean.Substring(4,2), 16)
            $b = [Convert]::ToInt32($clean.Substring(6,2), 16)
            return [System.Drawing.Color]::FromArgb($a, $r, $g, $b)
        } elseif ($clean.Length -eq 6) {
            $r = [Convert]::ToInt32($clean.Substring(0,2), 16)
            $g = [Convert]::ToInt32($clean.Substring(2,2), 16)
            $b = [Convert]::ToInt32($clean.Substring(4,2), 16)
            return [System.Drawing.Color]::FromArgb($r, $g, $b)
        }
        return [System.Drawing.Color]::DeepSkyBlue
    } catch {
        return [System.Drawing.Color]::DeepSkyBlue
    }
}

# True only for a well-formed "#RRGGBB" or "#AARRGGBB" hex color string.
function Test-HexColor([string]$hex) {
    if ([string]::IsNullOrWhiteSpace($hex)) { return $false }
    return ($hex -match '^#([0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})$')
}

# ------------------------------------------------------------------
# Fixed (recurring) schedules - an INDEPENDENT list stored in a single
# data\fixed-schedules.json (NOT one file per month, unlike events). Each entry
# recurs monthly / weekly / yearly, carries its own text color + an optional
# background color (drawn just behind its text line), and an optional holiday
# adjustment that shifts an occurrence off a holiday to the nearest workday
# (backward = earlier, forward = later).
# NOTE: Get-FixedSchedulesFilePath / Normalize-FixedSchedule / Load-FixedSchedules
# are DUPLICATED in edit-calendar-settings.ps1 (which also has the edit-only
# Save-FixedSchedules); keep both copies (schema, defaults, clamping) in sync, like
# the event/settings helpers. The holiday resolver + occurrence builder below are
# render-only (adjustment only happens at render time), like Load-Holidays.
# ------------------------------------------------------------------
function Get-FixedSchedulesFilePath {
    return (Join-Path $DataFolder "fixed-schedules.json")
}

# Coerce a raw parsed entry into a valid fixed-schedule object, or $null to skip it
# (missing/blank text). Clamps day/month to legal ranges and falls back to defaults for
# any missing/invalid field. bgColor is optional: '' means "no background".
function Normalize-FixedSchedule($item) {
    if ($null -eq $item) { return $null }
    if (-not ($item.PSObject.Properties.Name -contains 'text')) { return $null }
    $text = [string]$item.text
    if ([string]::IsNullOrWhiteSpace($text)) { return $null }

    $n = 0
    $color = '#4DABF7'
    if (($item.PSObject.Properties.Name -contains 'color') -and (Test-HexColor ([string]$item.color))) { $color = [string]$item.color }
    $bgColor = ''
    if (($item.PSObject.Properties.Name -contains 'bgColor') -and (Test-HexColor ([string]$item.bgColor))) { $bgColor = [string]$item.bgColor }

    $freq = 'monthly'
    if ($item.PSObject.Properties.Name -contains 'freq') {
        $f = [string]$item.freq
        if (@('monthly','weekly','yearly') -contains $f) { $freq = $f }
    }

    $md = 1
    if (($item.PSObject.Properties.Name -contains 'monthDay') -and [int]::TryParse([string]$item.monthDay, [ref]$n)) { $md = $n }
    if ($md -lt 1) { $md = 1 } elseif ($md -gt 31) { $md = 31 }

    $wd = 1
    if (($item.PSObject.Properties.Name -contains 'weekDay') -and [int]::TryParse([string]$item.weekDay, [ref]$n)) { $wd = $n }
    if ($wd -lt 0) { $wd = 0 } elseif ($wd -gt 6) { $wd = 6 }

    $mo = 1
    if (($item.PSObject.Properties.Name -contains 'month') -and [int]::TryParse([string]$item.month, [ref]$n)) { $mo = $n }
    if ($mo -lt 1) { $mo = 1 } elseif ($mo -gt 12) { $mo = 12 }

    $adj = 'none'
    if ($item.PSObject.Properties.Name -contains 'holidayAdjust') {
        $a = [string]$item.holidayAdjust
        if (@('none','backward','forward') -contains $a) { $adj = $a }
    }

    # doneDates lists the yyyy-MM-dd occurrence dates the user has marked completed - done is
    # per occurrence (this date), not per whole schedule. Coerced to an array of well-formed
    # date strings so a single-element array that JSON round-tripped to a scalar (or a stray
    # null) still normalizes cleanly. Legacy entries without the field default to none-done.
    $doneDates = @()
    if ($item.PSObject.Properties.Name -contains 'doneDates') {
        foreach ($dd in @($item.doneDates)) {
            $ds = [string]$dd
            if ($ds -match '^\d{4}-\d{2}-\d{2}$') { $doneDates += $ds }
        }
    }

    return [PSCustomObject]@{
        text = $text; color = $color; bgColor = $bgColor
        freq = $freq; monthDay = $md; weekDay = $wd; month = $mo; holidayAdjust = $adj; doneDates = $doneDates
    }
}

function Load-FixedSchedules {
    $path = Get-FixedSchedulesFilePath
    if (-not (Test-Path $path)) { return @() }
    try {
        $json = Get-Content -Path $path -Raw -Encoding UTF8
        if ([string]::IsNullOrWhiteSpace($json)) { return @() }
        $arr = $json | ConvertFrom-Json
        $result = @()
        foreach ($raw in @($arr)) {
            $normalized = Normalize-FixedSchedule $raw
            if ($null -ne $normalized) { $result += $normalized }
        }
        return $result
    } catch {
        Write-Warning "Failed to read $path, treating fixed schedules as empty. Error: $_"
        return @()
    }
}

# Holiday lookup for the fixed-schedule adjustment. Memoizes Load-Holidays per year so an
# adjustment that steps across a year boundary still resolves. A date is a "holiday"
# (non-workday) when its record says so; with no record (year file absent offline) fall back
# to the weekend rule - matching Draw-Month so a shift lands on a day that renders as a workday.
$script:HolidayYearCache = @{}
function Get-HolidaysForYear([int]$year) {
    if (-not $script:HolidayYearCache.ContainsKey($year)) {
        $script:HolidayYearCache[$year] = Load-Holidays (Get-Date -Year $year -Month 1 -Day 1)
    }
    return $script:HolidayYearCache[$year]
}
function Test-IsHolidayDate([DateTime]$d) {
    $map = Get-HolidaysForYear $d.Year
    $key = "{0:yyyy-MM-dd}" -f $d
    if ($map.ContainsKey($key)) { return [bool]$map[$key].isHoliday }
    return ($d.DayOfWeek -eq [System.DayOfWeek]::Sunday -or $d.DayOfWeek -eq [System.DayOfWeek]::Saturday)
}

# Shift a date off a holiday to the nearest workday. 'none' leaves it as-is; 'backward'
# steps to earlier days, 'forward' to later days. Guarded to at most 31 steps so a data
# glitch can never loop forever.
function Get-AdjustedDate([DateTime]$d, [string]$mode) {
    if ($mode -ne 'backward' -and $mode -ne 'forward') { return $d }
    $step = if ($mode -eq 'backward') { -1 } else { 1 }
    $cur = $d
    for ($i = 0; $i -lt 31 -and (Test-IsHolidayDate $cur); $i++) {
        $cur = $cur.AddDays($step)
    }
    return $cur
}

# Build a map of yyyy-MM-dd -> list of render items ({text,color,bgColor}) for every
# fixed-schedule occurrence between $fromMonth and $toMonth (inclusive, iterated by month).
# The caller widens the range one month beyond the shown panels so an occurrence that a
# holiday shift drifts across a month boundary still appears in whichever panel it lands in.
function Build-FixedOccurrences($schedules, [DateTime]$fromMonth, [DateTime]$toMonth) {
    $map = @{}
    if (@($schedules).Count -eq 0) { return $map }
    $m   = Get-Date -Year $fromMonth.Year -Month $fromMonth.Month -Day 1
    $end = Get-Date -Year $toMonth.Year   -Month $toMonth.Month   -Day 1
    while ($m -le $end) {
        $daysInMonth = [DateTime]::DaysInMonth($m.Year, $m.Month)
        foreach ($s in $schedules) {
            $rawDates = @()
            switch ($s.freq) {
                'monthly' {
                    $dom = [Math]::Min($s.monthDay, $daysInMonth)   # clamp e.g. 31 -> month end
                    $rawDates += (Get-Date -Year $m.Year -Month $m.Month -Day $dom)
                }
                'yearly' {
                    if ($s.month -eq $m.Month) {
                        $dom = [Math]::Min($s.monthDay, $daysInMonth)
                        $rawDates += (Get-Date -Year $m.Year -Month $m.Month -Day $dom)
                    }
                }
                'weekly' {
                    for ($d = 1; $d -le $daysInMonth; $d++) {
                        $dt = Get-Date -Year $m.Year -Month $m.Month -Day $d
                        if ([int]$dt.DayOfWeek -eq $s.weekDay) { $rawDates += $dt }
                    }
                }
            }
            foreach ($raw in $rawDates) {
                $adj = Get-AdjustedDate $raw $s.holidayAdjust
                $key = "{0:yyyy-MM-dd}" -f $adj
                if (-not $map.ContainsKey($key)) { $map[$key] = @() }
                # done for THIS occurrence: the (post-adjustment) render date is in doneDates.
                $map[$key] += [PSCustomObject]@{ text = $s.text; color = $s.color; bgColor = $s.bgColor; done = (@($s.doneDates) -contains $key) }
            }
        }
        $m = $m.AddMonths(1)
    }
    return $map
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
        titleColor      = '#FFFFFF'     # 月份標題（當月明亮；鄰月以 130/255 alpha 淡化）
        weekColor       = '#FFFFFF'     # 週標題列（日 一 二 …）
        textColor       = '#FFFFFF'     # 平日（非假日）的日期數字
        holidayTextColor = '#FFFFFF'    # 假日/週末的日期數字（預設白色＝同平日，避免與紅色高亮條同色看不見；可另設）
        focusColor      = '#FF4500'     # 今天的高亮底色條（bar reuses this color at focusBarOpacity）
        focusBarOpacity = 100           # 0-100; opacity % of today's highlight bar (100 = opaque)
        holidayColor    = '#E53935'     # 假日高亮底色條 + 節日名稱（bar reuses this at holidayBarOpacity）
        holidayBarOpacity = 100         # 0-100; opacity % of the holiday/weekend highlight bar (100 = opaque)
        doneColor       = '#9E9E9E'     # completed (done=true) events are drawn in this color instead of their own
        layoutMode      = 1             # 1-4 = 2x2 grid arrangements (see the layout block)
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
    $titc = $d.titleColor
    if (($raw.PSObject.Properties.Name -contains 'titleColor') -and (Test-HexColor ([string]$raw.titleColor))) {
        $titc = [string]$raw.titleColor
    }
    $wkc = $d.weekColor
    if (($raw.PSObject.Properties.Name -contains 'weekColor') -and (Test-HexColor ([string]$raw.weekColor))) {
        $wkc = [string]$raw.weekColor
    }
    $htc = $d.holidayTextColor
    if (($raw.PSObject.Properties.Name -contains 'holidayTextColor') -and (Test-HexColor ([string]$raw.holidayTextColor))) {
        $htc = [string]$raw.holidayTextColor
    }
    $fc = $d.focusColor
    if (($raw.PSObject.Properties.Name -contains 'focusColor') -and (Test-HexColor ([string]$raw.focusColor))) {
        $fc = [string]$raw.focusColor
    }
    $hc = $d.holidayColor
    if (($raw.PSObject.Properties.Name -contains 'holidayColor') -and (Test-HexColor ([string]$raw.holidayColor))) {
        $hc = [string]$raw.holidayColor
    }
    # Highlight-bar opacities (0-100 %); the bar reuses focus/holiday color at this alpha.
    $fbo = $d.focusBarOpacity
    if (($raw.PSObject.Properties.Name -contains 'focusBarOpacity') -and `
        [int]::TryParse([string]$raw.focusBarOpacity, [ref]$n)) { $fbo = $n }
    if ($fbo -lt 0)   { $fbo = 0 }
    if ($fbo -gt 100) { $fbo = 100 }
    $hbo = $d.holidayBarOpacity
    if (($raw.PSObject.Properties.Name -contains 'holidayBarOpacity') -and `
        [int]::TryParse([string]$raw.holidayBarOpacity, [ref]$n)) { $hbo = $n }
    if ($hbo -lt 0)   { $hbo = 0 }
    if ($hbo -gt 100) { $hbo = 100 }
    $doc = $d.doneColor
    if (($raw.PSObject.Properties.Name -contains 'doneColor') -and (Test-HexColor ([string]$raw.doneColor))) {
        $doc = [string]$raw.doneColor
    }

    # layoutMode is an integer 1-4; anything out of range falls back to the default.
    $lm = $d.layoutMode
    if (($raw.PSObject.Properties.Name -contains 'layoutMode') -and `
        [int]::TryParse([string]$raw.layoutMode, [ref]$n) -and $n -ge 1 -and $n -le 4) { $lm = $n }

    return [PSCustomObject]@{
        scalePercent    = $scale
        hAnchor         = $h
        vAnchor         = $v
        offsetX         = $ox
        offsetY         = $oy
        backgroundColor = $bg
        titleColor      = $titc
        weekColor       = $wkc
        textColor       = $tc
        holidayTextColor = $htc
        focusColor      = $fc
        focusBarOpacity = $fbo
        holidayColor    = $hc
        holidayBarOpacity = $hbo
        doneColor       = $doc
        layoutMode      = $lm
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
        # Never capture anything we wrote into data\ (our own render, past or present)
        # as the base photo - a path guard that survives the output filename/format.
        $dataFull = (Resolve-Path -LiteralPath $DataFolder).Path
        if ($wpFull.StartsWith($dataFull, [System.StringComparison]::OrdinalIgnoreCase)) { return }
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

# Physical-to-logical pixel ratio of the primary screen (1.0 at 100%, 1.5 at 150%).
# Because the process is now DPI-aware, FromHwnd(Zero).DpiX reports the physical DPI.
# The whole calendar is laid out in logical coordinates (unchanged geometry) and a
# single dpiScale world transform (below) supersamples it up to the physical-pixel
# bitmap, so high-DPI output gains real resolution without changing the layout.
$g0 = [System.Drawing.Graphics]::FromHwnd([IntPtr]::Zero)
$dpiScale = $g0.DpiX / 96.0
$g0.Dispose()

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

# Fonts and per-cell spacing are defined in the layout block below, once the
# canvas size is known.

# Ordinary (non-holiday) day numbers use the configurable weekday text color. The
# month title, the weekday header row (日 一 二 …), and the holiday-day numbers each
# get their own configurable color.
$brushText  = New-Object System.Drawing.SolidBrush((Convert-HexToColor $settings.textColor))
# Weekday header row (日 一 二 …).
$brushWeek  = New-Object System.Drawing.SolidBrush((Convert-HexToColor $settings.weekColor))
# Holiday / weekend day numbers (today's number keeps the ordinary weekday color).
$brushHolidayText = New-Object System.Drawing.SolidBrush((Convert-HexToColor $settings.holidayTextColor))

# Month/year title. The current month is drawn bright ($brushTitle); the neighbouring
# months' titles are dimmed - the title color at reduced alpha (130/255), a muted tint
# that reads over either a solid fill or the background photo - as a subtle cue. Their
# day cells (events, holidays, weekends) are drawn at full strength, like the current month.
$brushTitle = New-Object System.Drawing.SolidBrush((Convert-HexToColor $settings.titleColor))
$titleColorObj = Convert-HexToColor $settings.titleColor
$brushTitleDim = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(130, $titleColorObj.R, $titleColorObj.G, $titleColorObj.B))

# Today's focus color: drawn opaque for the day number, and reused for the highlight
# bar behind it at the configurable focusBarOpacity (0-100 %; 100 = opaque). The alpha
# is applied via GDI+'s default SourceOver compositing, so a lowered value lets the
# per-day background / photo show through the bar.
$focusColor = Convert-HexToColor $settings.focusColor
$brushToday = New-Object System.Drawing.SolidBrush($focusColor)

$gridColor = [System.Drawing.Color]::FromArgb(60,60,60)
$penGrid = New-Object System.Drawing.Pen($gridColor, 1)

$focusBarAlpha = [int][math]::Round($settings.focusBarOpacity / 100 * 255)
$todayHighlightColor = [System.Drawing.Color]::FromArgb($focusBarAlpha, $focusColor.R, $focusColor.G, $focusColor.B)
$brushTodayHighlight = New-Object System.Drawing.SolidBrush($todayHighlightColor)

# Holiday focus color: the holiday NAME label is drawn opaque in it, and the highlight bar
# behind the day number reuses it at the configurable holidayBarOpacity, mirroring today.
# (The holiday day NUMBER itself uses the separate holidayTextColor / $brushHolidayText.)
$holidayColor = Convert-HexToColor $settings.holidayColor
$brushHoliday = New-Object System.Drawing.SolidBrush($holidayColor)
$holidayBarAlpha = [int][math]::Round($settings.holidayBarOpacity / 100 * 255)
$holidayHighlightColor = [System.Drawing.Color]::FromArgb($holidayBarAlpha, $holidayColor.R, $holidayColor.G, $holidayColor.B)
$brushHolidayHighlight = New-Object System.Drawing.SolidBrush($holidayHighlightColor)

# Done color: completed events (done=true) are drawn in this color instead of their
# own per-event color, so finished items read as visually "greyed out" (default gray).
$doneColor = Convert-HexToColor $settings.doneColor

# The calendar is laid out against a "native" canvas the size of the full
# screen in LOGICAL pixels (this reproduces the original full-screen positioning).
# The world transform applied below scales/positions the whole thing per the saved
# settings AND supersamples logical->physical via dpiScale, so none of the layout
# math or per-cell drawing needs to know about scale/offset or DPI.
$canvasW = $width / $dpiScale
$canvasH = $height / $dpiScale

# layoutMode picks which three of the four 2x2 quadrants the months occupy (the
# fourth is left empty):
#   1  [prev][cur] / [next].    next month bottom-left
#   2  [prev][cur] / .[next]    next month bottom-right (under cur)
#   3  [prev]. / [cur][next]    prev month alone top-left
#   4  .[prev] / [cur][next]    prev month alone top-right
# Each month is drawn into its own rectangle {x,y,w,h}; Draw-Month (below) derives
# all cell geometry from it. All panels share one set of font sizes and spacing
# (defined below), since every arrangement uses the same half-size quadrants.
$prevDate = $Month.AddMonths(-1)
$nextDate = $Month.AddMonths(1)

# Events + holidays for all three months (previous / current / next) so every panel
# shows its own schedule and holiday styling. Holidays load per-year, so a neighbour
# in an adjacent year uses that year's file (or the weekend fallback when it is
# absent offline). $events / $holidays (loaded above) cover the current month.
$eventsPrev   = Load-MonthEvents $prevDate
$eventsNext   = Load-MonthEvents $nextDate
$holidaysPrev = Load-Holidays $prevDate
$holidaysNext = Load-Holidays $nextDate

# Fixed (recurring) schedules apply to EVERY shown month. Build the occurrence map once
# (keyed by full yyyy-MM-dd), widened one month beyond prev..next so a holiday-shifted
# occurrence that drifts across a month boundary still lands in a shown panel. The same
# map is handed to all three panels; each only looks up its own dates.
$fixedSchedules   = Load-FixedSchedules
$fixedOccurrences = Build-FixedOccurrences $fixedSchedules $prevDate.AddMonths(-1) $nextDate.AddMonths(1)

# Per-day background colors for all three months (previous / current / next), so every
# panel can fill its own days. Missing files yield empty tables (no fills).
$dayColors     = Load-DayColors $Month
$dayColorsPrev = Load-DayColors $prevDate
$dayColorsNext = Load-DayColors $nextDate

# Title / weekday-header / day-number fonts shrunk from the original 26/12/12 pt to
# reclaim fixed vertical space ($titleAreaH, $headerAreaH, $barH below shrink to match)
# so more of each cell's height is left for the (up to 5) event lines. The smaller
# day-number font also lets $bodyTop start higher (less room reserved for the number).
$fontTitle      = New-Object System.Drawing.Font("Microsoft JhengHei", 12, [System.Drawing.FontStyle]::Bold)
$fontHeader     = New-Object System.Drawing.Font("Microsoft JhengHei", 10, [System.Drawing.FontStyle]::Bold)
$fontDay        = New-Object System.Drawing.Font("Microsoft JhengHei", 9)
$fontDayToday   = New-Object System.Drawing.Font("Microsoft JhengHei", 9, [System.Drawing.FontStyle]::Bold)
$fontDayHoliday = New-Object System.Drawing.Font("Microsoft JhengHei", 9, [System.Drawing.FontStyle]::Bold)
# Event text size and $lineH are deliberately NOT fixed here. Draw-Month sizes them per
# panel from that month's actual cell height (see the adaptive block there): short 4-5
# week months, whose cells are tall, get larger, well-spread text that fills the cell,
# while the tightest 6-week month shrinks just enough that all $maxBodyLines lines still
# clear the cell bottom. Holiday-name labels share the same per-panel event font.
# Half-height cells are tight. $titleAreaH / $headerAreaH are the vertical bands the
# (small) title and weekday header reserve above the grid; trimming them lifts the grid
# so cells grow. The day number is drawn at the cell top (y+1), sitting fully inside the
# today/holiday highlight bar ($barH-2 tall, so ~y+1..y+16); $bodyTop then starts the
# event body just below that bar.
$titleAreaH = 22; $headerAreaH = 20; $barH = 18; $bodyTop = 18
$truncLen = 10; $maxBodyLines = 5

# Panel geometry. With these zeroed margins/gaps the four quadrants tile the full
# width and (canvasH - bottom margin) height edge-to-edge; raise $outerX / $gapX to
# inset them. $gapY mirrors $gapX so the vertical and horizontal gaps stay equal.
$outerX = 0; $outerTop = 0; $outerBottom = 60; $gapX = 0; $gapY = 10
$panelW = ($canvasW - 2 * $outerX - $gapX) / 2
$panelH = ($canvasH - $outerTop - $outerBottom - $gapY) / 2
$colX = @($outerX, ($outerX + $panelW + $gapX))       # left / right column X
$rowY = @($outerTop, ($outerTop + $panelH + $gapY))   # top / bottom row Y

# (row, col) of prev / cur / next for each 2x2 mode.
switch ($settings.layoutMode) {
    1       { $prevRC = @(0,0); $curRC = @(0,1); $nextRC = @(1,0) }  # next bottom-left
    2       { $prevRC = @(0,0); $curRC = @(0,1); $nextRC = @(1,1) }  # next bottom-right
    3       { $prevRC = @(0,0); $curRC = @(1,0); $nextRC = @(1,1) }  # prev alone top-left
    4       { $prevRC = @(0,1); $curRC = @(1,0); $nextRC = @(1,1) }  # prev alone top-right
    default { $prevRC = @(0,0); $curRC = @(0,1); $nextRC = @(1,0) }
}
$panels = @(
    [PSCustomObject]@{ date = $prevDate; isFocus = $false; x = $colX[$prevRC[1]]; y = $rowY[$prevRC[0]]; w = $panelW; h = $panelH }
    [PSCustomObject]@{ date = $Month;    isFocus = $true;  x = $colX[$curRC[1]];  y = $rowY[$curRC[0]];  w = $panelW; h = $panelH }
    [PSCustomObject]@{ date = $nextDate; isFocus = $false; x = $colX[$nextRC[1]]; y = $rowY[$nextRC[0]]; w = $panelW; h = $panelH }
)

# --- Apply the saved size/position. Everything drawn after this point uses
#     logical canvas coordinates; the transforms below map them onto the
#     physical-pixel wallpaper. Positioning math therefore uses the logical
#     screen size ($canvasW/$canvasH). Defaults (100% / center / middle / 0,0)
#     on a 100%-DPI screen yield the identity transform, i.e. the original
#     full-screen output. ---
$scale = $settings.scalePercent / 100.0
$scaledW = $canvasW * $scale
$scaledH = $canvasH * $scale

switch ($settings.hAnchor) {
    'left'  { $posX = 0 }
    'right' { $posX = $canvasW - $scaledW }
    default { $posX = ($canvasW - $scaledW) / 2 }   # center
}
switch ($settings.vAnchor) {
    'top'    { $posY = 0 }
    'bottom' { $posY = $canvasH - $scaledH }
    default  { $posY = ($canvasH - $scaledH) / 2 }  # middle
}
$posX += $settings.offsetX
$posY += $settings.offsetY

# Prepend the supersample scale (GDI+ prepends, so this outermost transform maps
# the logical layout up to the physical-pixel bitmap). Identity when dpiScale = 1.
$graphics.ScaleTransform([single]$dpiScale, [single]$dpiScale)
$graphics.TranslateTransform([single]$posX, [single]$posY)
$graphics.ScaleTransform([single]$scale, [single]$scale)

$weekdays = @("日","一","二","三","四","五","六")
$today = Get-Date

# Draw one month into its panel rectangle. Every month renders the full treatment -
# its own events, holiday/weekend styling, and holiday names. Two things mark the
# current month: its title is drawn in the bright text color (neighbours get the
# dimmed color) and today's highlight naturally lands in it. Cell geometry is derived
# from the rectangle, so the same routine serves both the 1-row and 2x2 layouts.
# Reads fixed fonts, brushes, and the profile spacing constants ($titleAreaH, $barH,
# $bodyTop, $truncLen, $maxBodyLines) from the enclosing script scope; the event font
# and $lineH are sized locally per panel from this month's cell height (see below).
function Draw-Month {
    param($px, $py, $pw, $ph, [DateTime]$mDate, [bool]$isFocus, [hashtable]$mEvents, [hashtable]$mHolidays, [hashtable]$mDayColors, [hashtable]$mFixed)

    $firstDay = Get-Date -Year $mDate.Year -Month $mDate.Month -Day 1
    $daysInMonth = [DateTime]::DaysInMonth($firstDay.Year, $firstDay.Month)
    $startCol = [int]$firstDay.DayOfWeek

    $cellW = $pw / 7
    $gridTop = $py + $titleAreaH + $headerAreaH
    # Fill the grid area with exactly the number of week-rows this month spans (4-6)
    # instead of a fixed 6, so day cells are as tall as possible (up to ~1.5x the old
    # fixed-6-row height for short months) while never overflowing the panel.
    $rowsNeeded = [int][math]::Ceiling(($startCol + $daysInMonth) / 7.0)
    $cellH = ($py + $ph - $gridTop) / $rowsNeeded

    # Size the event text to THIS month's cell height so each panel fills its own space:
    # pick the largest line height that still packs $maxBodyLines lines between $bodyTop
    # and the cell bottom (short 4-5 week months have taller cells -> bigger text; the
    # tightest 6-week month shrinks so line 5 still clears the bottom), then an event
    # font a touch smaller than the line. Clamped to a readable 8-12 pt / 11-18 px range
    # so tiny screens stay legible and huge (4-week / high-res) cells don't balloon.
    $lineH = [int][math]::Floor(($cellH - $bodyTop - 2) / $maxBodyLines)
    if ($lineH -lt 11) { $lineH = 11 } elseif ($lineH -gt 18) { $lineH = 18 }
    $evPt = [int][math]::Floor($lineH / 1.5)
    if ($evPt -lt 8) { $evPt = 8 } elseif ($evPt -gt 12) { $evPt = 12 }
    $fontEvent     = New-Object System.Drawing.Font("Microsoft JhengHei", $evPt)
    $fontEventDone = New-Object System.Drawing.Font("Microsoft JhengHei", $evPt, [System.Drawing.FontStyle]::Strikeout)

    # Month title. Use {0:%M} not {0:M}: a lone "M" is .NET's MonthDay pattern
    # (e.g. "8月1日"), whereas "%M" is the numeric month. The current month's title is
    # bright; the neighbouring months' titles are dimmed as a subtle cue.
    $titleText = "{0:yyyy} 年 {0:%M} 月" -f $mDate
    $titleBrush = if ($isFocus) { $brushTitle } else { $brushTitleDim }
    $graphics.DrawString($titleText, $fontTitle, $titleBrush, $px, $py)

    # Weekday header row (日 一 二 …).
    for ($c = 0; $c -lt 7; $c++) {
        $graphics.DrawString($weekdays[$c], $fontHeader, $brushWeek, ($px + $c * $cellW + 6), ($py + $titleAreaH))
    }

    for ($day = 1; $day -le $daysInMonth; $day++) {
        $index = $startCol + $day - 1
        $col = $index % 7
        # Use Floor, not [int] casting: [int] rounds to nearest (banker's rounding),
        # which would push index 4/5/6 into row 1 instead of row 0.
        $row = [int][math]::Floor($index / 7)

        $x = $px + $col * $cellW
        $y = $gridTop + $row * $cellH

        $dateKey = "{0:yyyy-MM-dd}" -f (Get-Date -Year $firstDay.Year -Month $firstDay.Month -Day $day)

        # Per-day background color: an optional solid fill covering the whole cell,
        # drawn first - under the grid outline, the today/holiday highlight bar, the
        # holiday name and the events - so it reads as that day's background. Days with
        # no saved color get no fill. Set/cleared per date in edit-calendar-settings.ps1.
        if ($mDayColors.ContainsKey($dateKey)) {
            $dayBgBrush = New-Object System.Drawing.SolidBrush((Convert-HexToColor $mDayColors[$dateKey]))
            $graphics.FillRectangle($dayBgBrush, $x, $y, $cellW, $cellH)
            $dayBgBrush.Dispose()
        }

        # Cell border. Draw it with smoothing OFF so the 1px pen lands on a single
        # device pixel: the cell coordinates are fractional ($cellW = $pw/7), and under
        # the global AntiAlias mode a 1px line at a fractional position gets smeared
        # across ~2 pixels (looking like a soft ~2px border). Restore smoothing right
        # after so the highlight bars and text keep their anti-aliasing.
        $prevSmoothing = $graphics.SmoothingMode
        $graphics.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::None
        $graphics.DrawRectangle($penGrid, $x, $y, $cellW, $cellH)
        $graphics.SmoothingMode = $prevSmoothing

        $isToday = ($today.Year -eq $firstDay.Year -and $today.Month -eq $firstDay.Month -and $today.Day -eq $day)

        # Holiday / weekend focus. When a holiday record exists, trust its isHoliday flag
        # (so a make-up workday 補班 on a Saturday is correctly NOT treated as a holiday);
        # only fall back to the plain weekend rule (col 0/6 = Sun/Sat) when no record is
        # available offline.
        $holidayRec = if ($mHolidays.ContainsKey($dateKey)) { $mHolidays[$dateKey] } else { $null }
        if ($holidayRec) {
            $isHolidayDay = [bool]$holidayRec.isHoliday
        } else {
            $isHolidayDay = ($col -eq 0 -or $col -eq 6)
        }

        # Today takes visual precedence over the holiday styling.
        if ($isToday) {
            $useFont = $fontDayToday; $useBrush = $brushText
            $graphics.FillRectangle($brushTodayHighlight, $x + 1, $y + 1, $cellW - 2, $barH - 2)
        } elseif ($isHolidayDay) {
            $useFont = $fontDayHoliday; $useBrush = $brushHolidayText
            $graphics.FillRectangle($brushHolidayHighlight, $x + 1, $y + 1, $cellW - 2, $barH - 2)
        } else {
            $useFont = $fontDay; $useBrush = $brushText
        }

        # Holiday name label (e.g. 春節, 國慶日). Only for real holidays with a description;
        # drawn as the first body line in the holiday color, pushing user events down one row.
        $bodyLine = 0
        if ($holidayRec -and $holidayRec.isHoliday -and -not [string]::IsNullOrWhiteSpace($holidayRec.description)) {
            $hname = [string]$holidayRec.description
            if ($hname.Length -gt $truncLen) { $hname = $hname.Substring(0, $truncLen) + "…" }
            $graphics.DrawString($hname, $fontEvent, $brushHoliday, ($x + 6), ($y + $bodyTop))
            $bodyLine = 1
        }

        # Merge this day's fixed-schedule occurrences (drawn first, as always-there anchors
        # like payday) with the user's own events for this date. Fixed items may carry a
        # background color painted just behind their text line, and an individual occurrence
        # (this date, via the schedule's doneDates) may be marked done -> greyed + struck-through.
        $fixedForDay = @()
        if ($null -ne $mFixed -and $mFixed.ContainsKey($dateKey)) { $fixedForDay = @($mFixed[$dateKey]) }
        $userForDay = @()
        if ($mEvents.ContainsKey($dateKey)) { $userForDay = @($mEvents[$dateKey]) }
        $dayEvents = @($fixedForDay) + @($userForDay)

        if ($dayEvents.Count -gt 0) {
            $graphics.DrawString("$day ( $($dayEvents.Count) )", $useFont, $useBrush, ($x + 6), ($y + 1))

            # Keep the cell body to at most $maxBodyLines lines, reserving the holiday-name line.
            $maxLines = [Math]::Min($maxBodyLines - $bodyLine, $dayEvents.Count)
            for ($i = 0; $i -lt $maxLines; $i++) {
                $eventItem = $dayEvents[$i]
                $text = [string]$eventItem.text
                if ($text.Length -gt $truncLen) { $text = $text.Substring(0, $truncLen) + "…" }
                # Completed events use the configurable done color (default gray) and a
                # struck-through font so they read as finished; open events keep their
                # own per-event color and the normal font.
                $isDone = ($eventItem.PSObject.Properties.Name -contains 'done') -and [bool]$eventItem.done
                $eventColor = if ($isDone) { $doneColor } else { Convert-HexToColor $eventItem.color }
                $eventFont  = if ($isDone) { $fontEventDone } else { $fontEvent }
                $ey = $y + $bodyTop + (($i + $bodyLine) * $lineH)
                $label = "• $text"

                # Fixed-schedule items may carry a background color drawn just behind their
                # text line (not the whole cell). Painted before the text so the text sits on top.
                $hasBg = ($eventItem.PSObject.Properties.Name -contains 'bgColor') -and (Test-HexColor ([string]$eventItem.bgColor))
                if ($hasBg) {
                    $sz = $graphics.MeasureString($label, $eventFont)
                    $bgBrush = New-Object System.Drawing.SolidBrush((Convert-HexToColor $eventItem.bgColor))
                    $graphics.FillRectangle($bgBrush, ($x + 6), $ey, $sz.Width, $sz.Height)
                    $bgBrush.Dispose()
                }

                $eventBrush = New-Object System.Drawing.SolidBrush($eventColor)
                $graphics.DrawString($label, $eventFont, $eventBrush, ($x + 6), $ey)
                $eventBrush.Dispose()
            }
        } else {
            $graphics.DrawString("$day", $useFont, $useBrush, ($x + 6), ($y + 1))
        }
    }

    # Per-panel event fonts were created for this month's cell size; release them.
    $fontEvent.Dispose()
    $fontEventDone.Dispose()
}

# Each panel draws its own month's events and holidays.
foreach ($p in $panels) {
    if ($p.isFocus) {
        $evts = $events;     $hols = $holidays;     $dcs = $dayColors
    } elseif ($p.date -lt $Month) {
        $evts = $eventsPrev; $hols = $holidaysPrev; $dcs = $dayColorsPrev
    } else {
        $evts = $eventsNext; $hols = $holidaysNext; $dcs = $dayColorsNext
    }
    Draw-Month $p.x $p.y $p.w $p.h $p.date $p.isFocus $evts $hols $dcs $fixedOccurrences
}

$bitmap.Save($ImagePath, [System.Drawing.Imaging.ImageFormat]::Png)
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
