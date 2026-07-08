<#
.SYNOPSIS
    Interactive dialog to add/view/edit/delete calendar events (each with its own color)
    and to configure the calendar's size and position on the wallpaper.

.DESCRIPTION
    Events (per date):
      - pick a date using the built-in calendar control,
      - existing events for that date are listed with a color swatch; select one and
        delete it, or double-click / click "編輯選取的行程" to change its text and color,
      - pick a color, type new event text, click "新增" to add it to that date.
    Events are saved one JSON file per month to .\data\events-yyyy-MM.json.

    Wallpaper size/position ("桌布設定" button):
      - a modal dialog to set the calendar's scale (%) and its horizontal/vertical
        anchor plus X/Y pixel offset on the full-screen wallpaper,
      - saved to .\data\settings.json and consumed by render-calendar-wallpaper.ps1.

    After any change, render-calendar-wallpaper.ps1 is invoked automatically (in the
    background) so the desktop wallpaper reflects the change.

.NOTES
    Run under Windows PowerShell (powershell.exe), which defaults to STA threading.
    Must be placed in the same folder as render-calendar-wallpaper.ps1.
#>

param(
    [switch]$HideConsole
)

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# Enable Windows visual styles so buttons/combos/group boxes pick up the OS (Win11) theme
# for a cleaner look. Must run before any control is created; owner-draw uses GDI+ DrawString
# and is unaffected by the text-rendering default.
[System.Windows.Forms.Application]::EnableVisualStyles()
[System.Windows.Forms.Application]::SetCompatibleTextRenderingDefault($false)

# When launched hidden (double-click .cmd), hide the console window this process
# inherited from cmd so only the settings dialog shows, no black box behind it.
# A brief flash may remain while cmd + PowerShell start up. (Mirror of the block
# in render-calendar-wallpaper.ps1 - keep both in sync.)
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

# Surface any top-level terminating error (e.g. building the dialog fails) as a
# popup. The .cmd launcher no longer keeps a console open, so this MessageBox is
# the sole notification for such failures. In-dialog errors keep their own
# MessageBox handling below. Only terminating errors trigger this.
trap {
    [System.Windows.Forms.MessageBox]::Show("設定視窗發生錯誤：`n`n$_", "桌面月曆", 'OK', 'Error') | Out-Null
    exit 1
}

# ------------------------------------------------------------------
# Shared configuration - must match render-calendar-wallpaper.ps1
# Data is stored in a "data" subfolder next to this script, not the user profile.
# ------------------------------------------------------------------
$DataFolder   = Join-Path $PSScriptRoot "data"
$RenderScript = Join-Path $PSScriptRoot "render-calendar-wallpaper.ps1"
$SettingsPath = Join-Path $DataFolder "settings.json"
# Base photo the calendar is composited over when backgroundColor is 'transparent'.
# A plain data file (not part of settings.json); written here by the background-image
# picker and by the render script's auto-capture. Must match render-calendar-wallpaper.ps1.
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

function Save-MonthEvents([DateTime]$date, $table) {
    $path = Get-MonthFilePath $date
    try {
        $table | ConvertTo-Json -Depth 5 | Set-Content -Path $path -Encoding UTF8
    } catch {
        [System.Windows.Forms.MessageBox]::Show("儲存行程失敗： $_", "錯誤") | Out-Null
    }
}

# Per-day background colors: data\day-colors-yyyy-MM.json, a flat
# { "yyyy-MM-dd": "#RRGGBB" } map. Get-DayColorsFilePath / Load-DayColors mirror the
# render script's copies (keep in sync); Save-DayColors is edit-side only, like
# Save-MonthEvents / Save-Settings. Malformed hex entries are skipped on read.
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

function Save-DayColors([DateTime]$date, $table) {
    $path = Get-DayColorsFilePath $date
    try {
        if ($table.Count -eq 0) {
            # No colors left this month: remove the file instead of leaving an empty map.
            if (Test-Path $path) { Remove-Item -LiteralPath $path -Force }
            return
        }
        $table | ConvertTo-Json -Depth 5 | Set-Content -Path $path -Encoding UTF8
    } catch {
        [System.Windows.Forms.MessageBox]::Show("儲存每日背景色失敗： $_", "錯誤") | Out-Null
    }
}

function Invoke-WallpaperRefresh([DateTime]$date) {
    if (-not (Test-Path $RenderScript)) {
        Write-Warning "找不到 render-calendar-wallpaper.ps1,略過桌布更新。請確認兩隻腳本放在同一資料夾。"
        return
    }
    # The wallpaper shows three months (previous / current / next) and the render only
    # applies itself as wallpaper when anchored on the real current month (it is launched
    # without -Month, so it defaults to today). A change to ANY of those three visible
    # months must therefore trigger a render; only edits to months outside that window
    # (which would not appear anyway) are skipped.
    $today = Get-Date
    $monthsFromNow = ($date.Year - $today.Year) * 12 + ($date.Month - $today.Month)
    if ([Math]::Abs($monthsFromNow) -le 1) {
        Start-Process -FilePath "powershell.exe" `
            -ArgumentList "-ExecutionPolicy Bypass -WindowStyle Hidden -File `"$RenderScript`" -HideConsole" `
            -WindowStyle Hidden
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

# Opacity helpers for the alpha-capable pickers (per-day background + fixed-schedule
# background). Alpha rides as the AA of an #AARRGGBB hex while the UI works in 0-100 %.
# These are edit-only: the render script just reads the combined hex via Convert-HexToColor.
function Get-HexOpacityPercent([string]$hex) {
    $clean = ([string]$hex).TrimStart('#')
    if ($clean.Length -eq 8) {
        try { return [int][math]::Round([Convert]::ToInt32($clean.Substring(0,2),16) / 255 * 100) } catch { return 100 }
    }
    return 100   # 6-digit / empty / malformed = fully opaque
}
# Combine an (opaque) RGB color from the ColorDialog with a 0-100 opacity into #AARRGGBB.
function Format-ArgbHex([System.Drawing.Color]$color, [int]$pct) {
    $a = [int][math]::Round($pct / 100 * 255)
    return "#{0:X2}{1:X2}{2:X2}{3:X2}" -f $a, $color.R, $color.G, $color.B
}

# ------------------------------------------------------------------
# Fixed (recurring) schedules - an INDEPENDENT list stored in a single
# data\fixed-schedules.json (NOT one file per month, unlike events). Each entry
# recurs monthly / weekly / yearly, with its own text color + optional background
# color and an optional holiday adjustment (shift off a holiday to the nearest
# workday, backward/forward). Get-FixedSchedulesFilePath / Normalize-FixedSchedule /
# Load-FixedSchedules MIRROR the render script's copies (keep in sync); Save-FixedSchedules
# is edit-side only, like Save-MonthEvents / Save-DayColors / Save-Settings.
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

# Save-FixedSchedules is edit-side only (the render script never writes the list). An empty
# list deletes the file. A single entry is wrapped in [ ] so the file is always a JSON array:
# ConvertTo-Json emits a bare object for a one-item collection, and (with an ArrayList in) the
# ,@(...) force-array idiom mis-serializes to a {value,Count} wrapper - so wrap explicitly.
function Save-FixedSchedules($list) {
    $path = Get-FixedSchedulesFilePath
    try {
        $arr = @($list)
        if ($arr.Count -eq 0) {
            if (Test-Path $path) { Remove-Item -LiteralPath $path -Force }
            return
        }
        $json = $arr | ConvertTo-Json -Depth 5
        if ($arr.Count -eq 1) { $json = "[$json]" }
        Set-Content -Path $path -Value $json -Encoding UTF8
    } catch {
        [System.Windows.Forms.MessageBox]::Show("儲存固定排程失敗： $_", "錯誤") | Out-Null
    }
}

# ------------------------------------------------------------------
# Per-occurrence "done" needs to show, for a selected date, which fixed schedules occur on
# that (post-holiday-adjustment) date, so the day list can toggle them. That requires the
# holiday resolver + occurrence math that was originally render-only. It is DUPLICATED here
# from render-calendar-wallpaper.ps1 (Load-Holidays / Get-HolidaysForYear / Test-IsHolidayDate
# / Get-AdjustedDate); keep both copies in sync like the other shared helpers. Load-Holidays
# reads the offline holidays-yyyy.json only (the edit dialog never hits the network either).
# ------------------------------------------------------------------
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
            $isH = $false
            if ($entry.PSObject.Properties.Name -contains 'isHoliday') { $isH = [bool]$entry.isHoliday }
            $result[$key] = [PSCustomObject]@{ isHoliday = $isH }
        }
        return $result
    } catch {
        Write-Warning "Failed to read $path, holidays fall back to weekends only. Error: $_"
        return @{}
    }
}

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
function Get-AdjustedDate([DateTime]$d, [string]$mode) {
    if ($mode -ne 'backward' -and $mode -ne 'forward') { return $d }
    $step = if ($mode -eq 'backward') { -1 } else { 1 }
    $cur = $d
    for ($i = 0; $i -lt 31 -and (Test-IsHolidayDate $cur); $i++) {
        $cur = $cur.AddDays($step)
    }
    return $cur
}

# For a selected date, return the fixed schedules that render on it (after holiday adjustment),
# each as a list item the day list can show + toggle. Mirrors Build-FixedOccurrences but is
# inverted (one date, and it carries schedIndex so the toggle can update the right schedule's
# doneDates). Neighbouring months are scanned too so an occurrence a holiday shift drifts onto
# this date is found. isFixed tags these apart from the day's own events in the shared list.
function Get-FixedOccurrencesForDate($schedules, [DateTime]$date) {
    $result = @()
    $arr = @($schedules)
    if ($arr.Count -eq 0) { return $result }
    $key = "{0:yyyy-MM-dd}" -f $date
    for ($si = 0; $si -lt $arr.Count; $si++) {
        $s = $arr[$si]
        $matched = $false
        foreach ($mOff in -1..1) {
            $m = $date.AddMonths($mOff)
            $daysInMonth = [DateTime]::DaysInMonth($m.Year, $m.Month)
            $rawDates = @()
            switch ($s.freq) {
                'monthly' {
                    $dom = [Math]::Min($s.monthDay, $daysInMonth)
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
                if (("{0:yyyy-MM-dd}" -f $adj) -eq $key) { $matched = $true; break }
            }
            if ($matched) { break }
        }
        if ($matched) {
            $isDone = @($s.doneDates) -contains $key
            $result += [PSCustomObject]@{
                isFixed = $true; schedIndex = $si; date = $key
                text = $s.text; color = $s.color; bgColor = $s.bgColor; done = $isDone
            }
        }
    }
    return $result
}

# ------------------------------------------------------------------
# Wallpaper layout settings - scale and position of the calendar on the
# full-screen wallpaper. Stored in data/settings.json.
# NOTE: Get-DefaultSettings / Normalize-Settings / Load-Settings are DUPLICATED
# in render-calendar-wallpaper.ps1; keep both copies (schema, defaults, clamping)
# in sync, exactly like the event helpers above.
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
        layoutMode      = 1             # 1-4 = 2x2 grid arrangements (see render script)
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

# Save-Settings is edit-side only (the render script never writes settings).
function Save-Settings($settings) {
    try {
        $settings | ConvertTo-Json | Set-Content -Path $SettingsPath -Encoding UTF8
    } catch {
        [System.Windows.Forms.MessageBox]::Show("儲存桌布設定失敗： $_", "錯誤") | Out-Null
    }
}

# ------------------------------------------------------------------
# State
# ------------------------------------------------------------------
$script:SelectedDate = Get-Date
$script:CurrentMonthEvents = Load-MonthEvents $script:SelectedDate
$script:CurrentMonthDayColors = Load-DayColors $script:SelectedDate
# Fixed schedules are global (not per-month); loaded once and reloaded after the 固定排程
# manager edits them. The selected date's occurrences are shown in the day list so an
# individual occurrence can be toggled done (its date is stored in the schedule's doneDates).
$script:FixedSchedules = Load-FixedSchedules
$script:SelectedEventColor = "#4DABF7"  # default color used for newly added events
$script:DefaultDayBgColor  = "#FFF3B0"  # picker seed when the selected day has no color yet
$script:DayBgPickedColor   = $script:DefaultDayBgColor  # RGB staged by 選色, committed to the day on 設定

# ------------------------------------------------------------------
# Main dialog
# ------------------------------------------------------------------
$form = New-Object System.Windows.Forms.Form
$form.Text = "編輯行事曆行程"
$form.ClientSize = New-Object System.Drawing.Size(448, 508)
$form.StartPosition = 'CenterScreen'
$form.FormBorderStyle = 'FixedDialog'
$form.MaximizeBox = $false
$form.MinimizeBox = $false
$form.Font = New-Object System.Drawing.Font("Microsoft JhengHei", 10)
$form.BackColor = [System.Drawing.Color]::White

# --- Date picker (left column). Kept a touch smaller so it stays compact beside the
# right-hand control groups. ---
$calendar = New-Object System.Windows.Forms.MonthCalendar
$calendar.Location = New-Object System.Drawing.Point(12, 12)
$calendar.MaxSelectionCount = 1
$calendar.Font = New-Object System.Drawing.Font("Microsoft JhengHei", 9)
$form.Controls.Add($calendar)

# --- Right column, group 1: wallpaper / color / fixed-schedule settings. 桌布設定 and 顏色設定
# share the top row; 固定排程 spans the row below so the three global-settings entry points read
# as one group. ---
$grpSettings = New-Object System.Windows.Forms.GroupBox
$grpSettings.Text = "桌布 / 顏色 / 排程"
$grpSettings.Location = New-Object System.Drawing.Point(256, 8)
$grpSettings.Size = New-Object System.Drawing.Size(180, 96)
$form.Controls.Add($grpSettings)

$wallpaperSettingsButton = New-Object System.Windows.Forms.Button
$wallpaperSettingsButton.Text = "桌布設定"
$wallpaperSettingsButton.Location = New-Object System.Drawing.Point(14, 24)
$wallpaperSettingsButton.Size = New-Object System.Drawing.Size(74, 30)
$grpSettings.Controls.Add($wallpaperSettingsButton)

$colorSettingsButton = New-Object System.Windows.Forms.Button
$colorSettingsButton.Text = "顏色設定"
$colorSettingsButton.Location = New-Object System.Drawing.Point(92, 24)
$colorSettingsButton.Size = New-Object System.Drawing.Size(74, 30)
$grpSettings.Controls.Add($colorSettingsButton)

$fixedSchedButton = New-Object System.Windows.Forms.Button
$fixedSchedButton.Text = "固定排程"
$fixedSchedButton.Location = New-Object System.Drawing.Point(14, 58)
$fixedSchedButton.Size = New-Object System.Drawing.Size(152, 30)
$grpSettings.Controls.Add($fixedSchedButton)

# --- Right column, group 2: per-day background color for the selected date. Three rows:
# (選色 picks an RGB into the swatch preview) / (不透明度 stages an opacity) / (設定 commits
# both + renders, 清除 removes). 選色 and 不透明度 stay local — only 設定/清除 save & render. ---
$grpDayBg = New-Object System.Windows.Forms.GroupBox
$grpDayBg.Text = "此日背景色"
$grpDayBg.Location = New-Object System.Drawing.Point(256, 112)
$grpDayBg.Size = New-Object System.Drawing.Size(180, 120)
$form.Controls.Add($grpDayBg)

# Row 1: swatch preview + 選色 (color picker, same as the other 選色 buttons).
$dayBgSwatch = New-Object System.Windows.Forms.Panel
$dayBgSwatch.Location = New-Object System.Drawing.Point(14, 26)
$dayBgSwatch.Size = New-Object System.Drawing.Size(28, 26)
$dayBgSwatch.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
$grpDayBg.Controls.Add($dayBgSwatch)

$dayBgPickButton = New-Object System.Windows.Forms.Button
$dayBgPickButton.Text = "選色"
$dayBgPickButton.Location = New-Object System.Drawing.Point(50, 25)
$dayBgPickButton.Size = New-Object System.Drawing.Size(60, 28)
$grpDayBg.Controls.Add($dayBgPickButton)

# Row 2: opacity (0-100 %) folded into the AA of #AARRGGBB at apply time. Adjusting it does
# not save or render — the staged value is only committed when 設定 is pressed.
$dayBgOpacityLabel = New-Object System.Windows.Forms.Label
$dayBgOpacityLabel.Text = "不透明度"
$dayBgOpacityLabel.Location = New-Object System.Drawing.Point(14, 62)
$dayBgOpacityLabel.Size = New-Object System.Drawing.Size(66, 22)
$grpDayBg.Controls.Add($dayBgOpacityLabel)

$dayBgOpacity = New-Object System.Windows.Forms.NumericUpDown
$dayBgOpacity.Location = New-Object System.Drawing.Point(82, 60)
$dayBgOpacity.Size = New-Object System.Drawing.Size(52, 24)
$dayBgOpacity.Minimum = 0
$dayBgOpacity.Maximum = 100
$dayBgOpacity.Value = 100
$grpDayBg.Controls.Add($dayBgOpacity)

$dayBgPctLabel = New-Object System.Windows.Forms.Label
$dayBgPctLabel.Text = "%"
$dayBgPctLabel.Location = New-Object System.Drawing.Point(138, 62)
$dayBgPctLabel.Size = New-Object System.Drawing.Size(20, 22)
$grpDayBg.Controls.Add($dayBgPctLabel)

# Row 3: 設定 commits the staged color + opacity (the only action here that renders);
# 清除 (moved beside it) removes the day's color.
$dayBgApplyButton = New-Object System.Windows.Forms.Button
$dayBgApplyButton.Text = "設定"
$dayBgApplyButton.Location = New-Object System.Drawing.Point(14, 88)
$dayBgApplyButton.Size = New-Object System.Drawing.Size(70, 28)
$grpDayBg.Controls.Add($dayBgApplyButton)

$dayBgClearButton = New-Object System.Windows.Forms.Button
$dayBgClearButton.Text = "清除"
$dayBgClearButton.Location = New-Object System.Drawing.Point(90, 88)
$dayBgClearButton.Size = New-Object System.Drawing.Size(70, 28)
$grpDayBg.Controls.Add($dayBgClearButton)

# --- Events area (full width, below the calendar / right-hand groups) ---
$dateLabel = New-Object System.Windows.Forms.Label
$dateLabel.Location = New-Object System.Drawing.Point(12, 234)
$dateLabel.Size = New-Object System.Drawing.Size(424, 26)
$dateLabel.Font = New-Object System.Drawing.Font("Microsoft JhengHei", 12, [System.Drawing.FontStyle]::Bold)
$form.Controls.Add($dateLabel)

# Discoverability hint: fixed-schedule occurrences show here as "[固定]"; double-clicking one
# toggles just this date's done state (the rest of the recurrence is unaffected).
$eventsHint = New-Object System.Windows.Forms.Label
$eventsHint.Text = "本日行程（[固定] 為固定排程，雙擊可編輯本日已完成）"
$eventsHint.Location = New-Object System.Drawing.Point(12, 262)
$eventsHint.Size = New-Object System.Drawing.Size(424, 18)
$eventsHint.ForeColor = [System.Drawing.Color]::Gray
$form.Controls.Add($eventsHint)

$listBox = New-Object System.Windows.Forms.ListBox
$listBox.Location = New-Object System.Drawing.Point(12, 284)
$listBox.Size = New-Object System.Drawing.Size(424, 150)
$listBox.DrawMode = [System.Windows.Forms.DrawMode]::OwnerDrawFixed
$listBox.ItemHeight = 24
$form.Controls.Add($listBox)

# Owner-draw handler: paints a color swatch followed by the event text.
$listBox.Add_DrawItem({
    param($sender, $e)
    if ($e.Index -lt 0) { return }
    $item = $listBox.Items[$e.Index]
    $e.DrawBackground()

    $swatchColor = Convert-HexToColor $item.color
    $swatchBrush = New-Object System.Drawing.SolidBrush($swatchColor)
    $swatchRect = New-Object System.Drawing.Rectangle(($e.Bounds.X + 4), ($e.Bounds.Y + 4), 14, 14)
    $e.Graphics.FillRectangle($swatchBrush, $swatchRect)
    $e.Graphics.DrawRectangle([System.Drawing.Pens]::Gray, $swatchRect)
    $swatchBrush.Dispose()

    # Completed items are shown struck-through and (when not selected) greyed out, mirroring
    # how the render greys them with the done color. Both the day's own events and fixed-
    # schedule occurrences carry a 'done' flag; the latter (isFixed) are prefixed "[固定]"
    # and their done is per this date, edited via a double-click child dialog.
    $isFixed = ($item.PSObject.Properties.Name -contains 'isFixed') -and [bool]$item.isFixed
    $isDone = ($item.PSObject.Properties.Name -contains 'done') -and [bool]$item.done
    $isSelected = (($e.State -band [System.Windows.Forms.DrawItemState]::Selected) -eq [System.Windows.Forms.DrawItemState]::Selected)
    $textBrush = if ($isSelected) { [System.Drawing.SystemBrushes]::HighlightText }
                 elseif ($isDone)  { [System.Drawing.Brushes]::Gray }
                 else              { [System.Drawing.SystemBrushes]::ControlText }
    $drawFont = if ($isDone) { New-Object System.Drawing.Font($e.Font, [System.Drawing.FontStyle]::Strikeout) } else { $e.Font }
    $label = if ($isFixed) { "[固定] " + [string]$item.text } else { [string]$item.text }
    $e.Graphics.DrawString($label, $drawFont, $textBrush, ($e.Bounds.X + 24), ($e.Bounds.Y + 3))
    if ($isDone) { $drawFont.Dispose() }

    $e.DrawFocusRectangle()
})

# --- Action buttons (order: 新增 / 編輯 / 刪除, equal size). 新增 opens the same child
# dialog as 編輯 (Show-EventEditDialog) instead of the old inline color/text row. ---
$addButton = New-Object System.Windows.Forms.Button
$addButton.Text = "新增"
$addButton.Location = New-Object System.Drawing.Point(12, 444)
$addButton.Size = New-Object System.Drawing.Size(132, 34)
$form.Controls.Add($addButton)

$editButton = New-Object System.Windows.Forms.Button
$editButton.Text = "編輯"
$editButton.Location = New-Object System.Drawing.Point(158, 444)
$editButton.Size = New-Object System.Drawing.Size(132, 34)
$form.Controls.Add($editButton)

$deleteButton = New-Object System.Windows.Forms.Button
$deleteButton.Text = "刪除"
$deleteButton.Location = New-Object System.Drawing.Point(304, 444)
$deleteButton.Size = New-Object System.Drawing.Size(132, 34)
$form.Controls.Add($deleteButton)

# ------------------------------------------------------------------
# Behavior
# ------------------------------------------------------------------
function Refresh-EventsList {
    $dateKey = "{0:yyyy-MM-dd}" -f $script:SelectedDate
    $dayName = (Get-Culture).DateTimeFormat.GetAbbreviatedDayName($script:SelectedDate.DayOfWeek)
    $dateLabel.Text = "選取日期：{0:yyyy/MM/dd}（{1}）" -f $script:SelectedDate, $dayName

    $listBox.Items.Clear()
    # Fixed-schedule occurrences for this date first (matching the render order, where fixed
    # anchors are drawn before the day's own events). These are tagged isFixed so the edit/
    # delete/toggle handlers treat them apart from the day's own events.
    foreach ($fx in (Get-FixedOccurrencesForDate $script:FixedSchedules $script:SelectedDate)) {
        $listBox.Items.Add($fx) | Out-Null
    }
    if ($script:CurrentMonthEvents.ContainsKey($dateKey)) {
        foreach ($item in $script:CurrentMonthEvents[$dateKey]) {
            $listBox.Items.Add($item) | Out-Null
        }
    }

    Refresh-DayBgSwatch
}

# Update the "此日背景色" swatch + opacity control to reflect the selected date's saved
# color, or a neutral control color when the day has none. The swatch shows the solid
# RGB (a WinForms Panel can't render partial alpha); the opacity is shown by the numeric.
function Refresh-DayBgSwatch {
    $dateKey = "{0:yyyy-MM-dd}" -f $script:SelectedDate
    if ($script:CurrentMonthDayColors.ContainsKey($dateKey)) {
        $c = Convert-HexToColor $script:CurrentMonthDayColors[$dateKey]
        $dayBgSwatch.BackColor = [System.Drawing.Color]::FromArgb(255, $c.R, $c.G, $c.B)
        $dayBgOpacity.Value = [Math]::Max(0, [Math]::Min(100, (Get-HexOpacityPercent $script:CurrentMonthDayColors[$dateKey])))
        # Stage the saved RGB so adjusting 不透明度 and pressing 設定 re-applies the same color.
        $script:DayBgPickedColor = "#{0:X2}{1:X2}{2:X2}" -f $c.R, $c.G, $c.B
    } else {
        $dayBgSwatch.BackColor = [System.Drawing.SystemColors]::Control
        # No color for this day: keep the last-picked color staged (defaults to DefaultDayBgColor)
        # so 選色 seeds sensibly; leave the numeric as-is so it seeds the next 設定.
    }
}

# Build a "label + swatch + 選色 button" row wired to a ColorDialog; returns the swatch/button
# so callers can enable/disable the row. Module-level so both the wallpaper (background) dialog
# and the colors dialog share one implementation. GetNewClosure() captures $swatch/$stateRef/$key
# so each row edits its own state entry.
function Add-ColorRow($parent, $labelText, $y, $stateRef, $key) {
    $lbl = New-Object System.Windows.Forms.Label
    $lbl.Text = $labelText
    $lbl.Location = New-Object System.Drawing.Point(15, ($y + 3))
    $lbl.Size = New-Object System.Drawing.Size(150, 24)
    $parent.Controls.Add($lbl)

    $swatch = New-Object System.Windows.Forms.Panel
    $swatch.Location = New-Object System.Drawing.Point(175, $y)
    $swatch.Size = New-Object System.Drawing.Size(28, 24)
    $swatch.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $swatch.BackColor = Convert-HexToColor $stateRef[$key]
    $parent.Controls.Add($swatch)

    $btn = New-Object System.Windows.Forms.Button
    $btn.Text = "選色"
    $btn.Location = New-Object System.Drawing.Point(210, ($y - 2))
    $btn.Size = New-Object System.Drawing.Size(60, 28)
    $btn.Add_Click({
        $cd = New-Object System.Windows.Forms.ColorDialog
        $cd.Color = $swatch.BackColor
        $cd.FullOpen = $true
        if ($cd.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            $stateRef[$key] = "#{0:X2}{1:X2}{2:X2}" -f $cd.Color.R, $cd.Color.G, $cd.Color.B
            $swatch.BackColor = $cd.Color
        }
    }.GetNewClosure())
    $parent.Controls.Add($btn)

    return [PSCustomObject]@{ Swatch = $swatch; Button = $btn }
}

# Modal dialog to edit the calendar's wallpaper size/position, background (transparency, solid
# color, photo) and the three-month layout. Text/focus/holiday/done colors live in the separate
# 顏色設定 dialog (Show-ColorSettingsDialog); this dialog preserves those settings fields
# untouched. Returns $true if saved.
function Show-WallpaperSettingsDialog {
    $current = Load-Settings

    $hCodes = @('left','center','right')
    $hNames = @('靠左','置中','靠右')
    $vCodes = @('top','middle','bottom')
    $vNames = @('靠上','置中','靠下')

    # Working background state (mutated by the color-picker closure below). backgroundColor
    # is split into a transparency checkbox plus a solid-color value; keep a usable hex
    # for the color picker even while 'transparent' is selected. Text/focus/holiday/done colors
    # are edited in Show-ColorSettingsDialog, so they are not part of this dialog's state.
    $st = @{
        bg       = if ($current.backgroundColor -eq 'transparent') { '#181818' } else { $current.backgroundColor }
        newImage = $null   # $null = leave base photo as-is; '__CLEAR__' = remove it; else a source path to copy in
    }

    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = "桌布設定（尺寸/位置/背景）"
    $dlg.Size = New-Object System.Drawing.Size(380, 540)
    $dlg.StartPosition = 'CenterScreen'
    $dlg.FormBorderStyle = 'FixedDialog'
    $dlg.MaximizeBox = $false
    $dlg.MinimizeBox = $false
    $dlg.Font = New-Object System.Drawing.Font("Microsoft JhengHei", 10)
    $dlg.BackColor = [System.Drawing.Color]::White

    $lblScale = New-Object System.Windows.Forms.Label
    $lblScale.Text = "縮放比例 (%)"
    $lblScale.Location = New-Object System.Drawing.Point(15, 18)
    $lblScale.Size = New-Object System.Drawing.Size(130, 24)
    $dlg.Controls.Add($lblScale)

    $numScale = New-Object System.Windows.Forms.NumericUpDown
    $numScale.Location = New-Object System.Drawing.Point(160, 15)
    $numScale.Size = New-Object System.Drawing.Size(120, 24)
    $numScale.Minimum = 20
    $numScale.Maximum = 100
    $numScale.Increment = 5
    $numScale.Value = $current.scalePercent
    $dlg.Controls.Add($numScale)

    $lblH = New-Object System.Windows.Forms.Label
    $lblH.Text = "水平位置"
    $lblH.Location = New-Object System.Drawing.Point(15, 53)
    $lblH.Size = New-Object System.Drawing.Size(130, 24)
    $dlg.Controls.Add($lblH)

    $cmbH = New-Object System.Windows.Forms.ComboBox
    $cmbH.Location = New-Object System.Drawing.Point(160, 50)
    $cmbH.Size = New-Object System.Drawing.Size(120, 24)
    $cmbH.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
    $cmbH.Items.AddRange($hNames)
    $hIdx = [Array]::IndexOf($hCodes, $current.hAnchor)
    if ($hIdx -lt 0) { $hIdx = 1 }
    $cmbH.SelectedIndex = $hIdx
    $dlg.Controls.Add($cmbH)

    $lblV = New-Object System.Windows.Forms.Label
    $lblV.Text = "垂直位置"
    $lblV.Location = New-Object System.Drawing.Point(15, 88)
    $lblV.Size = New-Object System.Drawing.Size(130, 24)
    $dlg.Controls.Add($lblV)

    $cmbV = New-Object System.Windows.Forms.ComboBox
    $cmbV.Location = New-Object System.Drawing.Point(160, 85)
    $cmbV.Size = New-Object System.Drawing.Size(120, 24)
    $cmbV.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
    $cmbV.Items.AddRange($vNames)
    $vIdx = [Array]::IndexOf($vCodes, $current.vAnchor)
    if ($vIdx -lt 0) { $vIdx = 1 }
    $cmbV.SelectedIndex = $vIdx
    $dlg.Controls.Add($cmbV)

    $lblOX = New-Object System.Windows.Forms.Label
    $lblOX.Text = "水平偏移 (px)"
    $lblOX.Location = New-Object System.Drawing.Point(15, 123)
    $lblOX.Size = New-Object System.Drawing.Size(130, 24)
    $dlg.Controls.Add($lblOX)

    $numOX = New-Object System.Windows.Forms.NumericUpDown
    $numOX.Location = New-Object System.Drawing.Point(160, 120)
    $numOX.Size = New-Object System.Drawing.Size(120, 24)
    $numOX.Minimum = -5000
    $numOX.Maximum = 5000
    $numOX.Increment = 10
    # Clamp in case settings.json was hand-edited beyond the control's range.
    $numOX.Value = [Math]::Max(-5000, [Math]::Min(5000, $current.offsetX))
    $dlg.Controls.Add($numOX)

    $lblOY = New-Object System.Windows.Forms.Label
    $lblOY.Text = "垂直偏移 (px)"
    $lblOY.Location = New-Object System.Drawing.Point(15, 158)
    $lblOY.Size = New-Object System.Drawing.Size(130, 24)
    $dlg.Controls.Add($lblOY)

    $numOY = New-Object System.Windows.Forms.NumericUpDown
    $numOY.Location = New-Object System.Drawing.Point(160, 155)
    $numOY.Size = New-Object System.Drawing.Size(120, 24)
    $numOY.Minimum = -5000
    $numOY.Maximum = 5000
    $numOY.Increment = 10
    $numOY.Value = [Math]::Max(-5000, [Math]::Min(5000, $current.offsetY))
    $dlg.Controls.Add($numOY)

    $hint = New-Object System.Windows.Forms.Label
    $hint.Text = "縮放 100% 為填滿螢幕；偏移量會在對齊之後再加上。"
    $hint.Location = New-Object System.Drawing.Point(15, 188)
    $hint.Size = New-Object System.Drawing.Size(345, 40)
    $hint.ForeColor = [System.Drawing.Color]::Gray
    $dlg.Controls.Add($hint)

    # --- Background (透明 / 純色 / 圖片) ---
    $lblColors = New-Object System.Windows.Forms.Label
    $lblColors.Text = "背景"
    $lblColors.Location = New-Object System.Drawing.Point(15, 232)
    $lblColors.Size = New-Object System.Drawing.Size(345, 22)
    $lblColors.Font = New-Object System.Drawing.Font("Microsoft JhengHei", 10, [System.Drawing.FontStyle]::Bold)
    $dlg.Controls.Add($lblColors)

    $chkTransparent = New-Object System.Windows.Forms.CheckBox
    $chkTransparent.Text = "背景透明（顯示下方背景圖片）"
    $chkTransparent.Location = New-Object System.Drawing.Point(15, 258)
    $chkTransparent.Size = New-Object System.Drawing.Size(345, 24)
    $chkTransparent.Checked = ($current.backgroundColor -eq 'transparent')
    $dlg.Controls.Add($chkTransparent)

    $bgRow = Add-ColorRow $dlg "背景顏色 (純色)" 290 $st 'bg'

    # The solid background color only applies when transparency is off.
    $chkTransparent.Add_CheckedChanged({
        $bgRow.Button.Enabled = -not $chkTransparent.Checked
    }.GetNewClosure())
    $bgRow.Button.Enabled = -not $chkTransparent.Checked

    $lblImg = New-Object System.Windows.Forms.Label
    $lblImg.Text = "背景圖片"
    $lblImg.Location = New-Object System.Drawing.Point(15, 327)
    $lblImg.Size = New-Object System.Drawing.Size(95, 24)
    $dlg.Controls.Add($lblImg)

    $lblImgStatus = New-Object System.Windows.Forms.Label
    $lblImgStatus.Location = New-Object System.Drawing.Point(112, 327)
    $lblImgStatus.Size = New-Object System.Drawing.Size(75, 24)
    if (Test-Path -LiteralPath $BaseWallpaperPath) {
        $lblImgStatus.Text = "已設定"; $lblImgStatus.ForeColor = [System.Drawing.Color]::Black
    } else {
        $lblImgStatus.Text = "未設定"; $lblImgStatus.ForeColor = [System.Drawing.Color]::Gray
    }
    $dlg.Controls.Add($lblImgStatus)

    $btnPickImg = New-Object System.Windows.Forms.Button
    $btnPickImg.Text = "選擇"
    $btnPickImg.Location = New-Object System.Drawing.Point(210, 324)
    $btnPickImg.Size = New-Object System.Drawing.Size(60, 28)
    $btnPickImg.Add_Click({
        $ofd = New-Object System.Windows.Forms.OpenFileDialog
        $ofd.Filter = "圖片檔 (*.jpg;*.jpeg;*.png;*.bmp)|*.jpg;*.jpeg;*.png;*.bmp|所有檔案 (*.*)|*.*"
        if ($ofd.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            $st.newImage = $ofd.FileName
            $lblImgStatus.Text = "已選新圖"
            $lblImgStatus.ForeColor = [System.Drawing.Color]::Black
        }
    }.GetNewClosure())
    $dlg.Controls.Add($btnPickImg)

    $btnClearImg = New-Object System.Windows.Forms.Button
    $btnClearImg.Text = "清除"
    $btnClearImg.Location = New-Object System.Drawing.Point(275, 324)
    $btnClearImg.Size = New-Object System.Drawing.Size(60, 28)
    $btnClearImg.Add_Click({
        $st.newImage = '__CLEAR__'
        $lblImgStatus.Text = "未設定"
        $lblImgStatus.ForeColor = [System.Drawing.Color]::Gray
    }.GetNewClosure())
    $dlg.Controls.Add($btnClearImg)

    $imgHint = New-Object System.Windows.Forms.Label
    $imgHint.Text = "透明背景時，月曆會疊在此圖片上；未設定則使用深色底。"
    $imgHint.Location = New-Object System.Drawing.Point(15, 356)
    $imgHint.Size = New-Object System.Drawing.Size(350, 34)
    $imgHint.ForeColor = [System.Drawing.Color]::Gray
    $dlg.Controls.Add($imgHint)

    $lblLayout = New-Object System.Windows.Forms.Label
    $lblLayout.Text = "排版方式"
    $lblLayout.Location = New-Object System.Drawing.Point(15, 400)
    $lblLayout.Size = New-Object System.Drawing.Size(90, 24)
    $dlg.Controls.Add($lblLayout)

    # Three-month arrangement. Index + 1 == layoutMode (1-4, all 2x2 grid variants).
    # Order/labels mirror the render script's layout block.
    $layoutNames = @(
        "1. 田字 · 次月左下",
        "2. 田字 · 次月右下",
        "3. 田字 · 前月左上",
        "4. 田字 · 前月右上"
    )
    $cmbLayout = New-Object System.Windows.Forms.ComboBox
    $cmbLayout.Location = New-Object System.Drawing.Point(110, 397)
    $cmbLayout.Size = New-Object System.Drawing.Size(250, 24)
    $cmbLayout.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
    $cmbLayout.Items.AddRange($layoutNames)
    $lmIdx = $current.layoutMode - 1
    if ($lmIdx -lt 0 -or $lmIdx -gt 3) { $lmIdx = 0 }
    $cmbLayout.SelectedIndex = $lmIdx
    $dlg.Controls.Add($cmbLayout)

    $okButton = New-Object System.Windows.Forms.Button
    $okButton.Text = "確定"
    $okButton.Location = New-Object System.Drawing.Point(95, 442)
    $okButton.Size = New-Object System.Drawing.Size(90, 32)
    $okButton.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $dlg.Controls.Add($okButton)

    $cancelButton = New-Object System.Windows.Forms.Button
    $cancelButton.Text = "取消"
    $cancelButton.Location = New-Object System.Drawing.Point(205, 442)
    $cancelButton.Size = New-Object System.Drawing.Size(90, 32)
    $cancelButton.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $dlg.Controls.Add($cancelButton)

    $dlg.AcceptButton = $okButton
    $dlg.CancelButton = $cancelButton

    $result = $dlg.ShowDialog()
    $saved = $false
    if ($result -eq [System.Windows.Forms.DialogResult]::OK) {
        $bgFinal = if ($chkTransparent.Checked) { 'transparent' } else { $st.bg }
        # Text/focus/holiday/done colors are owned by Show-ColorSettingsDialog; carry the
        # loaded values through unchanged so saving this dialog never disturbs them.
        $newSettings = [PSCustomObject]@{
            scalePercent    = [int]$numScale.Value
            hAnchor         = $hCodes[$cmbH.SelectedIndex]
            vAnchor         = $vCodes[$cmbV.SelectedIndex]
            offsetX         = [int]$numOX.Value
            offsetY         = [int]$numOY.Value
            backgroundColor = $bgFinal
            titleColor      = $current.titleColor
            weekColor       = $current.weekColor
            textColor       = $current.textColor
            holidayTextColor = $current.holidayTextColor
            focusColor      = $current.focusColor
            focusBarOpacity = $current.focusBarOpacity
            holidayColor    = $current.holidayColor
            holidayBarOpacity = $current.holidayBarOpacity
            doneColor       = $current.doneColor
            layoutMode      = ($cmbLayout.SelectedIndex + 1)
        }
        Save-Settings $newSettings

        # Apply the background-image change. base_wallpaper.img is a data file kept
        # out of settings.json, so it's copied/removed here rather than serialized.
        try {
            if ($st.newImage -eq '__CLEAR__') {
                if (Test-Path -LiteralPath $BaseWallpaperPath) { Remove-Item -LiteralPath $BaseWallpaperPath -Force }
            } elseif ($st.newImage) {
                Copy-Item -LiteralPath $st.newImage -Destination $BaseWallpaperPath -Force
            }
        } catch {
            [System.Windows.Forms.MessageBox]::Show("套用背景圖片失敗： $_", "錯誤") | Out-Null
        }

        $saved = $true
    }
    $dlg.Dispose()
    return $saved
}

# Modal dialog to edit the render colors split out of 桌布設定: month/year + day-number text,
# today's focus color (+ highlight-bar opacity), holidays'/weekends' focus color (+ opacity),
# and the completed-event color. Size/position/background/layout are owned by
# Show-WallpaperSettingsDialog; those loaded fields are carried through unchanged on save.
# Returns $true if saved.
function Show-ColorSettingsDialog {
    $current = Load-Settings

    # Working color state, mutated by the Add-ColorRow 選色 closures. Seven independent
    # colors: 月份標題 / 週標題 / 平日日期 / 假日日期 / 當日焦點條 / 假日焦點條(＋節日名稱) / 已完成。
    $st = @{
        title       = $current.titleColor
        week        = $current.weekColor
        text        = $current.textColor
        holidayText = $current.holidayTextColor
        focus       = $current.focusColor
        holiday     = $current.holidayColor
        done        = $current.doneColor
    }

    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = "顏色設定"
    $dlg.Size = New-Object System.Drawing.Size(392, 424)
    $dlg.StartPosition = 'CenterScreen'
    $dlg.FormBorderStyle = 'FixedDialog'
    $dlg.MaximizeBox = $false
    $dlg.MinimizeBox = $false
    $dlg.Font = New-Object System.Drawing.Font("Microsoft JhengHei", 10)
    $dlg.BackColor = [System.Drawing.Color]::White

    $titleRow       = Add-ColorRow $dlg "月份文字"     20  $st 'title'
    $weekRow        = Add-ColorRow $dlg "週文字"       58  $st 'week'
    $textRow        = Add-ColorRow $dlg "平日日期文字" 96  $st 'text'
    $holidayTextRow = Add-ColorRow $dlg "假日日期文字" 134 $st 'holidayText'
    $focusRow       = Add-ColorRow $dlg "當日焦點顏色" 172 $st 'focus'

    # Opacity of today's highlight bar (the "底色" behind the day number). The number
    # itself keeps its own color; only the bar reuses focusColor at this 0-100 % alpha.
    $numFocusOp = New-Object System.Windows.Forms.NumericUpDown
    $numFocusOp.Location = New-Object System.Drawing.Point(283, 172)
    $numFocusOp.Size = New-Object System.Drawing.Size(48, 24)
    $numFocusOp.Minimum = 0; $numFocusOp.Maximum = 100
    $numFocusOp.Value = [Math]::Max(0, [Math]::Min(100, $current.focusBarOpacity))
    $dlg.Controls.Add($numFocusOp)
    $lblFocusOp = New-Object System.Windows.Forms.Label
    $lblFocusOp.Text = "%"
    $lblFocusOp.Location = New-Object System.Drawing.Point(333, 175)
    $lblFocusOp.Size = New-Object System.Drawing.Size(24, 24)
    $dlg.Controls.Add($lblFocusOp)

    $holidayRow = Add-ColorRow $dlg "假日焦點顏色" 210 $st 'holiday'

    $numHolidayOp = New-Object System.Windows.Forms.NumericUpDown
    $numHolidayOp.Location = New-Object System.Drawing.Point(283, 210)
    $numHolidayOp.Size = New-Object System.Drawing.Size(48, 24)
    $numHolidayOp.Minimum = 0; $numHolidayOp.Maximum = 100
    $numHolidayOp.Value = [Math]::Max(0, [Math]::Min(100, $current.holidayBarOpacity))
    $dlg.Controls.Add($numHolidayOp)
    $lblHolidayOp = New-Object System.Windows.Forms.Label
    $lblHolidayOp.Text = "%"
    $lblHolidayOp.Location = New-Object System.Drawing.Point(333, 213)
    $lblHolidayOp.Size = New-Object System.Drawing.Size(24, 24)
    $dlg.Controls.Add($lblHolidayOp)

    $doneRow = Add-ColorRow $dlg "已完成顏色" 248 $st 'done'

    $hint = New-Object System.Windows.Forms.Label
    $hint.Text = "焦點顏色為日期底色的高亮條，右側 % 為不透明度；假日焦點色同時用於節日名稱文字。已完成行程改以「已完成顏色」顯示。"
    $hint.Location = New-Object System.Drawing.Point(15, 286)
    $hint.Size = New-Object System.Drawing.Size(360, 48)
    $hint.ForeColor = [System.Drawing.Color]::Gray
    $dlg.Controls.Add($hint)

    $okButton = New-Object System.Windows.Forms.Button
    $okButton.Text = "確定"
    $okButton.Location = New-Object System.Drawing.Point(100, 340)
    $okButton.Size = New-Object System.Drawing.Size(90, 32)
    $okButton.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $dlg.Controls.Add($okButton)

    $cancelButton = New-Object System.Windows.Forms.Button
    $cancelButton.Text = "取消"
    $cancelButton.Location = New-Object System.Drawing.Point(200, 340)
    $cancelButton.Size = New-Object System.Drawing.Size(90, 32)
    $cancelButton.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $dlg.Controls.Add($cancelButton)

    $dlg.AcceptButton = $okButton
    $dlg.CancelButton = $cancelButton

    $result = $dlg.ShowDialog()
    $saved = $false
    if ($result -eq [System.Windows.Forms.DialogResult]::OK) {
        # Size/position/background/layout belong to Show-WallpaperSettingsDialog; carry the
        # loaded values through unchanged so saving colors never disturbs them.
        $newSettings = [PSCustomObject]@{
            scalePercent    = $current.scalePercent
            hAnchor         = $current.hAnchor
            vAnchor         = $current.vAnchor
            offsetX         = $current.offsetX
            offsetY         = $current.offsetY
            backgroundColor = $current.backgroundColor
            titleColor      = $st.title
            weekColor       = $st.week
            textColor       = $st.text
            holidayTextColor = $st.holidayText
            focusColor      = $st.focus
            focusBarOpacity = [int]$numFocusOp.Value
            holidayColor    = $st.holiday
            holidayBarOpacity = [int]$numHolidayOp.Value
            doneColor       = $st.done
            layoutMode      = $current.layoutMode
        }
        Save-Settings $newSettings
        $saved = $true
    }
    $dlg.Dispose()
    return $saved
}

# Modal dialog to edit an existing event's text, color and done state. Seeded from
# $item ({text,color,done}); returns a new {text,color,done} PSCustomObject on OK, or
# $null on cancel (or when the text is left blank, mirroring the "新增" empty-text guard).
function Show-EventEditDialog($item, [string]$titleText = "編輯行程") {
    # Working color state, mutated by the 選色 closure below (same pattern as Add-ColorRow).
    $st = @{ color = $item.color }

    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = $titleText
    $dlg.Size = New-Object System.Drawing.Size(370, 235)
    $dlg.StartPosition = 'CenterParent'
    $dlg.FormBorderStyle = 'FixedDialog'
    $dlg.MaximizeBox = $false
    $dlg.MinimizeBox = $false
    $dlg.Font = New-Object System.Drawing.Font("Microsoft JhengHei", 10)
    $dlg.BackColor = [System.Drawing.Color]::White

    $lblText = New-Object System.Windows.Forms.Label
    $lblText.Text = "行程內容"
    $lblText.Location = New-Object System.Drawing.Point(15, 20)
    $lblText.Size = New-Object System.Drawing.Size(75, 24)
    $dlg.Controls.Add($lblText)

    $txtEdit = New-Object System.Windows.Forms.TextBox
    $txtEdit.Location = New-Object System.Drawing.Point(95, 17)
    $txtEdit.Size = New-Object System.Drawing.Size(250, 24)
    $txtEdit.Text = [string]$item.text
    $dlg.Controls.Add($txtEdit)

    $lblColor = New-Object System.Windows.Forms.Label
    $lblColor.Text = "顏色"
    $lblColor.Location = New-Object System.Drawing.Point(15, 60)
    $lblColor.Size = New-Object System.Drawing.Size(75, 24)
    $dlg.Controls.Add($lblColor)

    $swatch = New-Object System.Windows.Forms.Panel
    $swatch.Location = New-Object System.Drawing.Point(95, 57)
    $swatch.Size = New-Object System.Drawing.Size(28, 24)
    $swatch.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $swatch.BackColor = Convert-HexToColor $st.color
    $dlg.Controls.Add($swatch)

    $btnColor = New-Object System.Windows.Forms.Button
    $btnColor.Text = "選色"
    $btnColor.Location = New-Object System.Drawing.Point(130, 55)
    $btnColor.Size = New-Object System.Drawing.Size(60, 28)
    $btnColor.Add_Click({
        $cd = New-Object System.Windows.Forms.ColorDialog
        $cd.Color = $swatch.BackColor
        $cd.FullOpen = $true
        if ($cd.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            $st.color = "#{0:X2}{1:X2}{2:X2}" -f $cd.Color.R, $cd.Color.G, $cd.Color.B
            $swatch.BackColor = $cd.Color
        }
    }.GetNewClosure())
    $dlg.Controls.Add($btnColor)

    # "已完成" checkbox. Seeded from the item's done flag (legacy items normalize to
    # not-done); when checked, the render greys the event out with the done color.
    $chkDone = New-Object System.Windows.Forms.CheckBox
    $chkDone.Text = "已完成"
    $chkDone.Location = New-Object System.Drawing.Point(95, 95)
    $chkDone.Size = New-Object System.Drawing.Size(200, 24)
    $chkDone.Checked = ($item.PSObject.Properties.Name -contains 'done') -and [bool]$item.done
    $dlg.Controls.Add($chkDone)

    $okButton = New-Object System.Windows.Forms.Button
    $okButton.Text = "確定"
    $okButton.Location = New-Object System.Drawing.Point(85, 145)
    $okButton.Size = New-Object System.Drawing.Size(90, 32)
    $okButton.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $dlg.Controls.Add($okButton)

    $cancelButton = New-Object System.Windows.Forms.Button
    $cancelButton.Text = "取消"
    $cancelButton.Location = New-Object System.Drawing.Point(190, 145)
    $cancelButton.Size = New-Object System.Drawing.Size(90, 32)
    $cancelButton.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $dlg.Controls.Add($cancelButton)

    $dlg.AcceptButton = $okButton
    $dlg.CancelButton = $cancelButton

    $result = $dlg.ShowDialog()
    $edited = $null
    if ($result -eq [System.Windows.Forms.DialogResult]::OK -and `
        -not [string]::IsNullOrWhiteSpace($txtEdit.Text)) {
        $edited = [PSCustomObject]@{ text = $txtEdit.Text; color = $st.color; done = $chkDone.Checked }
    }
    $dlg.Dispose()
    return $edited
}

# ------------------------------------------------------------------
# Fixed (recurring) schedules UI
# ------------------------------------------------------------------

# One-line human-readable description of a fixed schedule, for the manager list.
function Get-FixedScheduleDesc($s) {
    $weekNames = @('日','一','二','三','四','五','六')
    switch ($s.freq) {
        'monthly' { $when = "每月 {0} 日" -f $s.monthDay }
        'weekly'  { $when = "每週 {0}" -f $weekNames[$s.weekDay] }
        'yearly'  { $when = "每年 {0}/{1}" -f $s.month, $s.monthDay }
        default   { $when = "" }
    }
    switch ($s.holidayAdjust) {
        'backward' { $adj = "  (遇假日往前)" }
        'forward'  { $adj = "  (遇假日往後)" }
        default    { $adj = "" }
    }
    return "$when　$($s.text)$adj"
}

# Modal dialog to edit one fixed schedule. Seeded from $item; returns a new normalized-shape
# PSCustomObject on OK (blank text cancels, mirroring the event dialog), or $null on cancel.
function Show-FixedScheduleEditDialog($item) {
    $weekNames = @('日','一','二','三','四','五','六')
    $freqCodes = @('monthly','weekly','yearly')
    $freqNames = @('每月固定日','每週固定星期','每年固定月日')
    $adjCodes  = @('none','backward','forward')
    $adjNames  = @('不調整','遇假日往前到平日','遇假日往後到平日')

    # Working color state, mutated by the 選色 closures below (same pattern as Add-ColorRow).
    $st = @{ color = $item.color; bgColor = $item.bgColor }

    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = "編輯固定排程"
    $dlg.Size = New-Object System.Drawing.Size(420, 400)
    $dlg.StartPosition = 'CenterParent'
    $dlg.FormBorderStyle = 'FixedDialog'
    $dlg.MaximizeBox = $false
    $dlg.MinimizeBox = $false
    $dlg.Font = New-Object System.Drawing.Font("Microsoft JhengHei", 10)
    $dlg.BackColor = [System.Drawing.Color]::White

    $lblText = New-Object System.Windows.Forms.Label
    $lblText.Text = "內容"
    $lblText.Location = New-Object System.Drawing.Point(15, 20)
    $lblText.Size = New-Object System.Drawing.Size(80, 24)
    $dlg.Controls.Add($lblText)

    $txt = New-Object System.Windows.Forms.TextBox
    $txt.Location = New-Object System.Drawing.Point(110, 17)
    $txt.Size = New-Object System.Drawing.Size(255, 24)
    $txt.Text = [string]$item.text
    $dlg.Controls.Add($txt)

    $lblFreq = New-Object System.Windows.Forms.Label
    $lblFreq.Text = "重複方式"
    $lblFreq.Location = New-Object System.Drawing.Point(15, 58)
    $lblFreq.Size = New-Object System.Drawing.Size(80, 24)
    $dlg.Controls.Add($lblFreq)

    $cmbFreq = New-Object System.Windows.Forms.ComboBox
    $cmbFreq.Location = New-Object System.Drawing.Point(110, 55)
    $cmbFreq.Size = New-Object System.Drawing.Size(180, 24)
    $cmbFreq.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
    $cmbFreq.Items.AddRange($freqNames)
    $fi = [Array]::IndexOf($freqCodes, $item.freq); if ($fi -lt 0) { $fi = 0 }
    $cmbFreq.SelectedIndex = $fi
    $dlg.Controls.Add($cmbFreq)

    # Frequency-specific parameter controls, all stacked at y=95 and toggled by 重複方式.
    $lblMDay = New-Object System.Windows.Forms.Label
    $lblMDay.Text = "日 (1-31)"
    $lblMDay.Location = New-Object System.Drawing.Point(15, 98)
    $lblMDay.Size = New-Object System.Drawing.Size(90, 24)
    $dlg.Controls.Add($lblMDay)
    $numMDay = New-Object System.Windows.Forms.NumericUpDown
    $numMDay.Location = New-Object System.Drawing.Point(110, 95)
    $numMDay.Size = New-Object System.Drawing.Size(120, 24)
    $numMDay.Minimum = 1; $numMDay.Maximum = 31
    $numMDay.Value = [Math]::Max(1, [Math]::Min(31, $item.monthDay))
    $dlg.Controls.Add($numMDay)

    $lblWeek = New-Object System.Windows.Forms.Label
    $lblWeek.Text = "星期"
    $lblWeek.Location = New-Object System.Drawing.Point(15, 98)
    $lblWeek.Size = New-Object System.Drawing.Size(90, 24)
    $dlg.Controls.Add($lblWeek)
    $cmbWeek = New-Object System.Windows.Forms.ComboBox
    $cmbWeek.Location = New-Object System.Drawing.Point(110, 95)
    $cmbWeek.Size = New-Object System.Drawing.Size(120, 24)
    $cmbWeek.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
    $cmbWeek.Items.AddRange(@($weekNames | ForEach-Object { "星期$_" }))
    $cmbWeek.SelectedIndex = [Math]::Max(0, [Math]::Min(6, $item.weekDay))
    $dlg.Controls.Add($cmbWeek)

    $lblYMon = New-Object System.Windows.Forms.Label
    $lblYMon.Text = "月 (1-12)"
    $lblYMon.Location = New-Object System.Drawing.Point(15, 98)
    $lblYMon.Size = New-Object System.Drawing.Size(90, 24)
    $dlg.Controls.Add($lblYMon)
    $numYMon = New-Object System.Windows.Forms.NumericUpDown
    $numYMon.Location = New-Object System.Drawing.Point(110, 95)
    $numYMon.Size = New-Object System.Drawing.Size(70, 24)
    $numYMon.Minimum = 1; $numYMon.Maximum = 12
    $numYMon.Value = [Math]::Max(1, [Math]::Min(12, $item.month))
    $dlg.Controls.Add($numYMon)
    $lblYDay = New-Object System.Windows.Forms.Label
    $lblYDay.Text = "日"
    $lblYDay.Location = New-Object System.Drawing.Point(190, 98)
    $lblYDay.Size = New-Object System.Drawing.Size(30, 24)
    $dlg.Controls.Add($lblYDay)
    $numYDay = New-Object System.Windows.Forms.NumericUpDown
    $numYDay.Location = New-Object System.Drawing.Point(225, 95)
    $numYDay.Size = New-Object System.Drawing.Size(70, 24)
    $numYDay.Minimum = 1; $numYDay.Maximum = 31
    $numYDay.Value = [Math]::Max(1, [Math]::Min(31, $item.monthDay))
    $dlg.Controls.Add($numYDay)

    # Show only the controls that belong to the chosen frequency.
    $updateFreqControls = {
        $f = $freqCodes[$cmbFreq.SelectedIndex]
        $isM = ($f -eq 'monthly'); $isW = ($f -eq 'weekly'); $isY = ($f -eq 'yearly')
        $lblMDay.Visible = $isM; $numMDay.Visible = $isM
        $lblWeek.Visible = $isW; $cmbWeek.Visible = $isW
        $lblYMon.Visible = $isY; $numYMon.Visible = $isY; $lblYDay.Visible = $isY; $numYDay.Visible = $isY
    }.GetNewClosure()
    $cmbFreq.Add_SelectedIndexChanged($updateFreqControls)
    & $updateFreqControls

    $lblColor = New-Object System.Windows.Forms.Label
    $lblColor.Text = "文字顏色"
    $lblColor.Location = New-Object System.Drawing.Point(15, 138)
    $lblColor.Size = New-Object System.Drawing.Size(90, 24)
    $dlg.Controls.Add($lblColor)
    $swColor = New-Object System.Windows.Forms.Panel
    $swColor.Location = New-Object System.Drawing.Point(110, 135)
    $swColor.Size = New-Object System.Drawing.Size(28, 24)
    $swColor.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $swColor.BackColor = Convert-HexToColor $st.color
    $dlg.Controls.Add($swColor)
    $btnColor = New-Object System.Windows.Forms.Button
    $btnColor.Text = "選色"
    $btnColor.Location = New-Object System.Drawing.Point(145, 133)
    $btnColor.Size = New-Object System.Drawing.Size(60, 28)
    $btnColor.Add_Click({
        $cd = New-Object System.Windows.Forms.ColorDialog
        $cd.Color = $swColor.BackColor
        $cd.FullOpen = $true
        if ($cd.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            $st.color = "#{0:X2}{1:X2}{2:X2}" -f $cd.Color.R, $cd.Color.G, $cd.Color.B
            $swColor.BackColor = $cd.Color
        }
    }.GetNewClosure())
    $dlg.Controls.Add($btnColor)

    $lblBg = New-Object System.Windows.Forms.Label
    $lblBg.Text = "底色"
    $lblBg.Location = New-Object System.Drawing.Point(15, 178)
    $lblBg.Size = New-Object System.Drawing.Size(90, 24)
    $dlg.Controls.Add($lblBg)
    $swBg = New-Object System.Windows.Forms.Panel
    $swBg.Location = New-Object System.Drawing.Point(110, 175)
    $swBg.Size = New-Object System.Drawing.Size(28, 24)
    $swBg.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    # Swatch shows the solid RGB only (a Panel can't render partial alpha); the numeric shows opacity.
    $swBg.BackColor = if (Test-HexColor $st.bgColor) { $bc = Convert-HexToColor $st.bgColor; [System.Drawing.Color]::FromArgb(255, $bc.R, $bc.G, $bc.B) } else { [System.Drawing.SystemColors]::Control }
    $dlg.Controls.Add($swBg)

    # Background opacity (0-100 %), folded into $st.bgColor as the AA of #AARRGGBB. Compact
    # "[numeric] %" layout matching the wallpaper dialog. Created before the 選色 button so
    # that button's closure can read this control's live value.
    $numBgOp = New-Object System.Windows.Forms.NumericUpDown
    $numBgOp.Location = New-Object System.Drawing.Point(285, 175)
    $numBgOp.Size = New-Object System.Drawing.Size(48, 24)
    $numBgOp.Minimum = 0; $numBgOp.Maximum = 100
    $numBgOp.Value = [Math]::Max(0, [Math]::Min(100, (Get-HexOpacityPercent $st.bgColor)))
    $dlg.Controls.Add($numBgOp)
    $lblBgOp = New-Object System.Windows.Forms.Label
    $lblBgOp.Text = "%"
    $lblBgOp.Location = New-Object System.Drawing.Point(335, 178)
    $lblBgOp.Size = New-Object System.Drawing.Size(20, 24)
    $dlg.Controls.Add($lblBgOp)

    $btnBg = New-Object System.Windows.Forms.Button
    $btnBg.Text = "選色"
    $btnBg.Location = New-Object System.Drawing.Point(145, 173)
    $btnBg.Size = New-Object System.Drawing.Size(60, 28)
    $btnBg.Add_Click({
        $cd = New-Object System.Windows.Forms.ColorDialog
        $cd.Color = if (Test-HexColor $st.bgColor) { Convert-HexToColor $st.bgColor } else { [System.Drawing.Color]::White }
        $cd.FullOpen = $true
        if ($cd.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            $st.bgColor = Format-ArgbHex $cd.Color ([int]$numBgOp.Value)
            $swBg.BackColor = [System.Drawing.Color]::FromArgb(255, $cd.Color.R, $cd.Color.G, $cd.Color.B)
        }
    }.GetNewClosure())
    $dlg.Controls.Add($btnBg)
    $btnBgClear = New-Object System.Windows.Forms.Button
    $btnBgClear.Text = "無底色"
    $btnBgClear.Location = New-Object System.Drawing.Point(210, 173)
    $btnBgClear.Size = New-Object System.Drawing.Size(70, 28)
    $btnBgClear.Add_Click({
        $st.bgColor = ''
        $swBg.BackColor = [System.Drawing.SystemColors]::Control
    }.GetNewClosure())
    $dlg.Controls.Add($btnBgClear)
    # Re-fold the opacity into an existing bgColor when the numeric changes (value is
    # baked on OK via $st.bgColor). No-op while there is no background color.
    $numBgOp.Add_ValueChanged({
        if (Test-HexColor $st.bgColor) {
            $bc2 = Convert-HexToColor $st.bgColor
            $st.bgColor = Format-ArgbHex $bc2 ([int]$numBgOp.Value)
        }
    }.GetNewClosure())

    $lblAdj = New-Object System.Windows.Forms.Label
    $lblAdj.Text = "遇假日"
    $lblAdj.Location = New-Object System.Drawing.Point(15, 218)
    $lblAdj.Size = New-Object System.Drawing.Size(90, 24)
    $dlg.Controls.Add($lblAdj)
    $cmbAdj = New-Object System.Windows.Forms.ComboBox
    $cmbAdj.Location = New-Object System.Drawing.Point(110, 215)
    $cmbAdj.Size = New-Object System.Drawing.Size(255, 24)
    $cmbAdj.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
    $cmbAdj.Items.AddRange($adjNames)
    $ai = [Array]::IndexOf($adjCodes, $item.holidayAdjust); if ($ai -lt 0) { $ai = 0 }
    $cmbAdj.SelectedIndex = $ai
    $dlg.Controls.Add($cmbAdj)

    $adjHint = New-Object System.Windows.Forms.Label
    $adjHint.Text = "「平日」為非假日（含補班日）；跨月調整會顯示在落點當月。"
    $adjHint.Location = New-Object System.Drawing.Point(15, 245)
    $adjHint.Size = New-Object System.Drawing.Size(350, 34)
    $adjHint.ForeColor = [System.Drawing.Color]::Gray
    $dlg.Controls.Add($adjHint)

    $okButton = New-Object System.Windows.Forms.Button
    $okButton.Text = "確定"
    $okButton.Location = New-Object System.Drawing.Point(95, 300)
    $okButton.Size = New-Object System.Drawing.Size(90, 32)
    $okButton.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $dlg.Controls.Add($okButton)

    $cancelButton = New-Object System.Windows.Forms.Button
    $cancelButton.Text = "取消"
    $cancelButton.Location = New-Object System.Drawing.Point(205, 300)
    $cancelButton.Size = New-Object System.Drawing.Size(90, 32)
    $cancelButton.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $dlg.Controls.Add($cancelButton)

    $dlg.AcceptButton = $okButton
    $dlg.CancelButton = $cancelButton

    $result = $dlg.ShowDialog()
    $edited = $null
    if ($result -eq [System.Windows.Forms.DialogResult]::OK -and `
        -not [string]::IsNullOrWhiteSpace($txt.Text)) {
        $freq = $freqCodes[$cmbFreq.SelectedIndex]
        # monthDay comes from whichever day control the chosen frequency shows.
        $md = if ($freq -eq 'yearly') { [int]$numYDay.Value } else { [int]$numMDay.Value }
        $edited = [PSCustomObject]@{
            text          = $txt.Text
            color         = $st.color
            bgColor       = $st.bgColor
            freq          = $freq
            monthDay      = $md
            weekDay       = $cmbWeek.SelectedIndex
            month         = [int]$numYMon.Value
            holidayAdjust = $adjCodes[$cmbAdj.SelectedIndex]
            # Editing the template must not wipe the per-occurrence done history: carry it through.
            doneDates     = $(if ($item.PSObject.Properties.Name -contains 'doneDates') { @($item.doneDates) } else { @() })
        }
    }
    $dlg.Dispose()
    return $edited
}

# Repopulate the manager list from the working set. Uses script-scoped state so the button
# handlers (which run outside this function's scope) can see it, like the main form's controls.
function Refresh-FixedList {
    $script:FixedList.Items.Clear()
    foreach ($s in $script:FixedWork) { $script:FixedList.Items.Add($s) | Out-Null }
}

function Add-FixedSchedule {
    $default = [PSCustomObject]@{ text=''; color='#4DABF7'; bgColor=''; freq='monthly'; monthDay=1; weekDay=1; month=1; holidayAdjust='none'; doneDates=@() }
    $edited = Show-FixedScheduleEditDialog $default
    if ($null -ne $edited) {
        $script:FixedWork.Add($edited) | Out-Null
        Save-FixedSchedules $script:FixedWork
        $script:FixedChanged = $true
        Refresh-FixedList
    }
}

function Edit-SelectedFixed {
    if ($script:FixedList.SelectedIndex -lt 0) {
        [System.Windows.Forms.MessageBox]::Show("請先選取要編輯的排程。", "提示") | Out-Null; return
    }
    $idx = $script:FixedList.SelectedIndex
    $edited = Show-FixedScheduleEditDialog $script:FixedWork[$idx]
    if ($null -ne $edited) {
        $script:FixedWork[$idx] = $edited
        Save-FixedSchedules $script:FixedWork
        $script:FixedChanged = $true
        Refresh-FixedList
    }
}

function Delete-SelectedFixed {
    if ($script:FixedList.SelectedIndex -lt 0) {
        [System.Windows.Forms.MessageBox]::Show("請先選取要刪除的排程。", "提示") | Out-Null; return
    }
    $script:FixedWork.RemoveAt($script:FixedList.SelectedIndex)
    Save-FixedSchedules $script:FixedWork
    $script:FixedChanged = $true
    Refresh-FixedList
}

# Manager dialog for the independent fixed-schedule list. Returns $true if the list changed
# (so the caller can refresh the wallpaper). Saves on every add/edit/delete.
function Show-FixedSchedulesDialog {
    $script:FixedWork = [System.Collections.ArrayList]@(Load-FixedSchedules)
    $script:FixedChanged = $false

    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = "固定排程"
    $dlg.Size = New-Object System.Drawing.Size(480, 420)
    $dlg.StartPosition = 'CenterParent'
    $dlg.FormBorderStyle = 'FixedDialog'
    $dlg.MaximizeBox = $false
    $dlg.MinimizeBox = $false
    $dlg.Font = New-Object System.Drawing.Font("Microsoft JhengHei", 10)
    $dlg.BackColor = [System.Drawing.Color]::White

    $lblHint = New-Object System.Windows.Forms.Label
    $lblHint.Text = "獨立於一般行程的週期性排程，會顯示在每個月的對應日期。"
    $lblHint.Location = New-Object System.Drawing.Point(12, 10)
    $lblHint.Size = New-Object System.Drawing.Size(440, 24)
    $lblHint.ForeColor = [System.Drawing.Color]::Gray
    $dlg.Controls.Add($lblHint)

    $script:FixedList = New-Object System.Windows.Forms.ListBox
    $script:FixedList.Location = New-Object System.Drawing.Point(12, 40)
    $script:FixedList.Size = New-Object System.Drawing.Size(440, 258)
    $script:FixedList.DrawMode = [System.Windows.Forms.DrawMode]::OwnerDrawFixed
    $script:FixedList.ItemHeight = 24
    $dlg.Controls.Add($script:FixedList)

    # Owner-draw: text-color swatch, an optional background-color swatch, then the description.
    $script:FixedList.Add_DrawItem({
        param($sender, $e)
        if ($e.Index -lt 0) { return }
        $item = $script:FixedList.Items[$e.Index]
        $e.DrawBackground()

        $sw = New-Object System.Drawing.SolidBrush((Convert-HexToColor $item.color))
        $r = New-Object System.Drawing.Rectangle(($e.Bounds.X + 4), ($e.Bounds.Y + 5), 14, 14)
        $e.Graphics.FillRectangle($sw, $r)
        $e.Graphics.DrawRectangle([System.Drawing.Pens]::Gray, $r)
        $sw.Dispose()

        if (Test-HexColor ([string]$item.bgColor)) {
            $sw2 = New-Object System.Drawing.SolidBrush((Convert-HexToColor $item.bgColor))
            $r2 = New-Object System.Drawing.Rectangle(($e.Bounds.X + 22), ($e.Bounds.Y + 5), 14, 14)
            $e.Graphics.FillRectangle($sw2, $r2)
            $e.Graphics.DrawRectangle([System.Drawing.Pens]::Gray, $r2)
            $sw2.Dispose()
        }

        $isSelected = (($e.State -band [System.Windows.Forms.DrawItemState]::Selected) -eq [System.Windows.Forms.DrawItemState]::Selected)
        $textBrush = if ($isSelected) { [System.Drawing.SystemBrushes]::HighlightText } else { [System.Drawing.SystemBrushes]::ControlText }
        $e.Graphics.DrawString((Get-FixedScheduleDesc $item), $e.Font, $textBrush, ($e.Bounds.X + 44), ($e.Bounds.Y + 3))
        $e.DrawFocusRectangle()
    })
    $script:FixedList.Add_DoubleClick({ Edit-SelectedFixed })

    $btnAdd = New-Object System.Windows.Forms.Button
    $btnAdd.Text = "新增"
    $btnAdd.Location = New-Object System.Drawing.Point(12, 310)
    $btnAdd.Size = New-Object System.Drawing.Size(90, 32)
    $btnAdd.Add_Click({ Add-FixedSchedule })
    $dlg.Controls.Add($btnAdd)

    $btnEdit = New-Object System.Windows.Forms.Button
    $btnEdit.Text = "編輯"
    $btnEdit.Location = New-Object System.Drawing.Point(110, 310)
    $btnEdit.Size = New-Object System.Drawing.Size(90, 32)
    $btnEdit.Add_Click({ Edit-SelectedFixed })
    $dlg.Controls.Add($btnEdit)

    $btnDel = New-Object System.Windows.Forms.Button
    $btnDel.Text = "刪除"
    $btnDel.Location = New-Object System.Drawing.Point(208, 310)
    $btnDel.Size = New-Object System.Drawing.Size(90, 32)
    $btnDel.Add_Click({ Delete-SelectedFixed })
    $dlg.Controls.Add($btnDel)

    $btnClose = New-Object System.Windows.Forms.Button
    $btnClose.Text = "關閉"
    $btnClose.Location = New-Object System.Drawing.Point(362, 310)
    $btnClose.Size = New-Object System.Drawing.Size(90, 32)
    $btnClose.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $dlg.Controls.Add($btnClose)

    $dlg.AcceptButton = $btnClose
    Refresh-FixedList
    $dlg.ShowDialog() | Out-Null
    $dlg.Dispose()
    return $script:FixedChanged
}

$calendar.Add_DateSelected({
    param($sender, $e)
    $script:SelectedDate = $e.Start
    $script:CurrentMonthEvents = Load-MonthEvents $script:SelectedDate
    $script:CurrentMonthDayColors = Load-DayColors $script:SelectedDate
    Refresh-EventsList
})

$wallpaperSettingsButton.Add_Click({
    # Settings affect the current wallpaper regardless of the selected date, so
    # refresh against today (which always falls in the rendered three-month window).
    if (Show-WallpaperSettingsDialog) {
        Invoke-WallpaperRefresh (Get-Date)
    }
})

$colorSettingsButton.Add_Click({
    # Colors affect the whole wallpaper, so refresh against today (always inside the
    # rendered three-month window) just like 桌布設定.
    if (Show-ColorSettingsDialog) {
        Invoke-WallpaperRefresh (Get-Date)
    }
})

$fixedSchedButton.Add_Click({
    # Fixed schedules are global (not tied to the selected date), so refresh against
    # today (which always falls in the rendered three-month window).
    if (Show-FixedSchedulesDialog) {
        # The manager saved its add/edit/delete to disk; reload the in-memory copy so the
        # selected day's list shows the current occurrences.
        $script:FixedSchedules = Load-FixedSchedules
        Refresh-EventsList
        Invoke-WallpaperRefresh (Get-Date)
    }
})

$deleteButton.Add_Click({
    if ($listBox.SelectedIndex -lt 0) {
        [System.Windows.Forms.MessageBox]::Show("請先選取要刪除的行程。", "提示") | Out-Null
        return
    }
    $sel = $listBox.Items[$listBox.SelectedIndex]
    if (($sel.PSObject.Properties.Name -contains 'isFixed') -and [bool]$sel.isFixed) {
        [System.Windows.Forms.MessageBox]::Show("固定排程請至「固定排程」管理；雙擊可編輯本日已完成。", "提示") | Out-Null
        return
    }
    $dateKey = "{0:yyyy-MM-dd}" -f $script:SelectedDate

    # Rebuild the day's own events excluding the selected index (so duplicate-text entries are
    # handled correctly). Fixed occurrences (isFixed) exist in the list only for display/toggle
    # and are never persisted into the day's events, so skip them here.
    $remaining = @()
    for ($i = 0; $i -lt $listBox.Items.Count; $i++) {
        $it = $listBox.Items[$i]
        if (($it.PSObject.Properties.Name -contains 'isFixed') -and [bool]$it.isFixed) { continue }
        if ($i -eq $listBox.SelectedIndex) { continue }
        $remaining += $it
    }

    if ($remaining.Count -gt 0) {
        $script:CurrentMonthEvents[$dateKey] = $remaining
    } elseif ($script:CurrentMonthEvents.ContainsKey($dateKey)) {
        $script:CurrentMonthEvents.Remove($dateKey)
    }

    Save-MonthEvents $script:SelectedDate $script:CurrentMonthEvents
    Refresh-EventsList
    Invoke-WallpaperRefresh $script:SelectedDate
})

# Child dialog for a fixed-schedule occurrence. Unlike a normal event it has only a "已完成"
# checkbox for THIS date - the recurrence rule, text and colors are edited in the 固定排程
# manager, not per occurrence. Seeded from this date's done state; returns the checkbox value
# ($true/$false) on OK, or $null on cancel.
function Show-FixedOccurrenceDoneDialog($occ) {
    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = "編輯固定排程"
    $dlg.Size = New-Object System.Drawing.Size(320, 190)
    $dlg.StartPosition = 'CenterParent'
    $dlg.FormBorderStyle = 'FixedDialog'
    $dlg.MaximizeBox = $false
    $dlg.MinimizeBox = $false
    $dlg.Font = New-Object System.Drawing.Font("Microsoft JhengHei", 10)
    $dlg.BackColor = [System.Drawing.Color]::White

    $lbl = New-Object System.Windows.Forms.Label
    $lbl.Text = "{0}　[固定] {1}" -f $occ.date, $occ.text
    $lbl.Location = New-Object System.Drawing.Point(15, 18)
    $lbl.Size = New-Object System.Drawing.Size(285, 44)
    $dlg.Controls.Add($lbl)

    $chk = New-Object System.Windows.Forms.CheckBox
    $chk.Text = "已完成"
    $chk.Location = New-Object System.Drawing.Point(18, 70)
    $chk.Size = New-Object System.Drawing.Size(200, 24)
    $chk.Checked = [bool]$occ.done
    $dlg.Controls.Add($chk)

    $ok = New-Object System.Windows.Forms.Button
    $ok.Text = "確定"
    $ok.Location = New-Object System.Drawing.Point(40, 110)
    $ok.Size = New-Object System.Drawing.Size(90, 32)
    $ok.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $dlg.Controls.Add($ok)

    $cancel = New-Object System.Windows.Forms.Button
    $cancel.Text = "取消"
    $cancel.Location = New-Object System.Drawing.Point(150, 110)
    $cancel.Size = New-Object System.Drawing.Size(90, 32)
    $cancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $dlg.Controls.Add($cancel)

    $dlg.AcceptButton = $ok
    $dlg.CancelButton = $cancel

    $result = $dlg.ShowDialog()
    $ret = if ($result -eq [System.Windows.Forms.DialogResult]::OK) { [bool]$chk.Checked } else { $null }
    $dlg.Dispose()
    return $ret
}

# Apply THIS date's done state for a fixed-schedule occurrence: make the source schedule's
# doneDates contain (or not) the occurrence date to match $done, persist, and refresh so the
# list + wallpaper update. The occurrence carries schedIndex into $script:FixedSchedules
# (stable within a refresh cycle).
function Set-FixedDone($occ, [bool]$done) {
    $idx = [int]$occ.schedIndex
    if ($idx -lt 0 -or $idx -ge @($script:FixedSchedules).Count) { return }
    $s = $script:FixedSchedules[$idx]
    $dateKey = [string]$occ.date
    $dd = @(@($s.doneDates) | Where-Object { $_ -ne $dateKey })   # drop any existing entry
    if ($done) { $dd = @($dd) + $dateKey }                        # add back only if now done
    $s.doneDates = @($dd)
    Save-FixedSchedules $script:FixedSchedules
    Refresh-EventsList
    Invoke-WallpaperRefresh $script:SelectedDate
}

# Shared by the "編輯選取的行程" button and double-clicking a list item.
function Edit-SelectedEvent {
    if ($listBox.SelectedIndex -lt 0) {
        [System.Windows.Forms.MessageBox]::Show("請先選取要編輯的行程。", "提示") | Out-Null
        return
    }
    $selectedIndex = $listBox.SelectedIndex
    $sel = $listBox.Items[$selectedIndex]
    $dateKey = "{0:yyyy-MM-dd}" -f $script:SelectedDate

    # A fixed-schedule occurrence's recurrence/colors are edited in the 固定排程 manager; here a
    # child dialog only sets THIS date's done state (add/remove it from the schedule's doneDates).
    if (($sel.PSObject.Properties.Name -contains 'isFixed') -and [bool]$sel.isFixed) {
        $newDone = Show-FixedOccurrenceDoneDialog $sel
        if ($null -eq $newDone) { return }
        Set-FixedDone $sel ([bool]$newDone)
        return
    }

    $edited = Show-EventEditDialog $sel
    if ($null -eq $edited) { return }

    # Rebuild the day's own events, replacing only the selected item so duplicate-text entries
    # are handled correctly. Fixed occurrences (isFixed) are display-only and must not be
    # written into the day's events, so skip them.
    $items = @()
    for ($i = 0; $i -lt $listBox.Items.Count; $i++) {
        $it = $listBox.Items[$i]
        if (($it.PSObject.Properties.Name -contains 'isFixed') -and [bool]$it.isFixed) { continue }
        if ($i -eq $selectedIndex) { $items += $edited } else { $items += $it }
    }
    $script:CurrentMonthEvents[$dateKey] = $items

    Save-MonthEvents $script:SelectedDate $script:CurrentMonthEvents
    Refresh-EventsList
    Invoke-WallpaperRefresh $script:SelectedDate
}

$editButton.Add_Click({ Edit-SelectedEvent })
$listBox.Add_DoubleClick({ Edit-SelectedEvent })

$addButton.Add_Click({
    # 新增 reuses the same child dialog as 編輯 (seeded blank); returns $null on cancel or
    # blank text (the dialog's existing empty-text guard).
    $seed = [PSCustomObject]@{ text = ''; color = $script:SelectedEventColor; done = $false }
    $newItem = Show-EventEditDialog $seed "新增行程"
    if ($null -eq $newItem) { return }
    $dateKey = "{0:yyyy-MM-dd}" -f $script:SelectedDate

    $items = @()
    if ($script:CurrentMonthEvents.ContainsKey($dateKey)) {
        $items = @($script:CurrentMonthEvents[$dateKey])
    }
    $items += $newItem
    $script:CurrentMonthEvents[$dateKey] = $items
    # Remember the chosen color so the next 新增 seeds with it.
    $script:SelectedEventColor = $newItem.color

    Save-MonthEvents $script:SelectedDate $script:CurrentMonthEvents
    Refresh-EventsList
    Invoke-WallpaperRefresh $script:SelectedDate
})

# 選色: pick the day's background RGB into the swatch preview only — the choice (and the
# opacity numeric) are not saved or rendered until 設定 is pressed.
$dayBgPickButton.Add_Click({
    $cd = New-Object System.Windows.Forms.ColorDialog
    $cd.Color = Convert-HexToColor $script:DayBgPickedColor
    $cd.FullOpen = $true
    if ($cd.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $script:DayBgPickedColor = "#{0:X2}{1:X2}{2:X2}" -f $cd.Color.R, $cd.Color.G, $cd.Color.B
        $dayBgSwatch.BackColor = [System.Drawing.Color]::FromArgb(255, $cd.Color.R, $cd.Color.G, $cd.Color.B)
    }
})

# 設定: commit the staged color + opacity for the selected day, then save and render. This is
# the only per-day-background action that renders (選色 and 不透明度 stay local until now).
$dayBgApplyButton.Add_Click({
    $dateKey = "{0:yyyy-MM-dd}" -f $script:SelectedDate
    # ColorDialog only returns RGB; fold in the opacity numeric to store #AARRGGBB.
    $c = Convert-HexToColor $script:DayBgPickedColor
    $script:CurrentMonthDayColors[$dateKey] = Format-ArgbHex $c ([int]$dayBgOpacity.Value)
    Save-DayColors $script:SelectedDate $script:CurrentMonthDayColors
    Refresh-DayBgSwatch
    Invoke-WallpaperRefresh $script:SelectedDate
})

$dayBgClearButton.Add_Click({
    $dateKey = "{0:yyyy-MM-dd}" -f $script:SelectedDate
    if ($script:CurrentMonthDayColors.ContainsKey($dateKey)) {
        $script:CurrentMonthDayColors.Remove($dateKey)
        Save-DayColors $script:SelectedDate $script:CurrentMonthDayColors
        Refresh-DayBgSwatch
        Invoke-WallpaperRefresh $script:SelectedDate
    }
})

Refresh-EventsList
# Render the wallpaper once on launch so it reflects the current data/settings before
# the user makes any edit (Get-Date anchors on today, so this always passes the +-1
# month window inside Invoke-WallpaperRefresh and triggers a render).
Invoke-WallpaperRefresh (Get-Date)
[System.Windows.Forms.Application]::Run($form)
