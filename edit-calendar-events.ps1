<#
.SYNOPSIS
    Interactive dialog to add/view/delete calendar events (each with its own color),
    stored one JSON file per month.

.DESCRIPTION
    Step 2.1: pick a date using the built-in calendar control.
    Step 2.2: existing events for that date are listed with a color swatch; select
              one and delete it.
    Step 2.3: pick a color, type new event text, click "新增" to add it to that date.

    Changes are saved immediately to .\data\events-yyyy-MM.json. If the edited date
    falls in the current real-world month, render-calendar-wallpaper.ps1 is invoked
    automatically (in the background) so the desktop wallpaper reflects the change.

.NOTES
    Run under Windows PowerShell (powershell.exe), which defaults to STA threading.
    Must be placed in the same folder as render-calendar-wallpaper.ps1.
#>

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# ------------------------------------------------------------------
# Shared configuration - must match render-calendar-wallpaper.ps1
# Data is stored in a "data" subfolder next to this script, not the user profile.
# ------------------------------------------------------------------
$DataFolder   = Join-Path $PSScriptRoot "data"
$RenderScript = Join-Path $PSScriptRoot "render-calendar-wallpaper.ps1"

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

function Save-MonthEvents([DateTime]$date, $table) {
    $path = Get-MonthFilePath $date
    try {
        $table | ConvertTo-Json -Depth 5 | Set-Content -Path $path -Encoding UTF8
    } catch {
        [System.Windows.Forms.MessageBox]::Show("儲存行程失敗: $_", "錯誤") | Out-Null
    }
}

function Invoke-WallpaperRefresh([DateTime]$date) {
    if (-not (Test-Path $RenderScript)) {
        Write-Warning "找不到 render-calendar-wallpaper.ps1,略過桌布更新。請確認兩隻腳本放在同一資料夾。"
        return
    }
    $today = Get-Date
    if ($date.Year -eq $today.Year -and $date.Month -eq $today.Month) {
        Start-Process -FilePath "powershell.exe" `
            -ArgumentList "-ExecutionPolicy Bypass -WindowStyle Hidden -File `"$RenderScript`"" `
            -WindowStyle Hidden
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

# ------------------------------------------------------------------
# State
# ------------------------------------------------------------------
$script:SelectedDate = Get-Date
$script:CurrentMonthEvents = Load-MonthEvents $script:SelectedDate
$script:SelectedEventColor = "#4DABF7"  # default color used for newly added events

# ------------------------------------------------------------------
# Main dialog
# ------------------------------------------------------------------
$form = New-Object System.Windows.Forms.Form
$form.Text = "編輯行事曆行程"
$form.Size = New-Object System.Drawing.Size(420, 520)
$form.StartPosition = 'CenterScreen'
$form.FormBorderStyle = 'FixedDialog'
$form.MaximizeBox = $false
$form.MinimizeBox = $false

# --- Step 2.1: date picker ---
$calendar = New-Object System.Windows.Forms.MonthCalendar
$calendar.Location = New-Object System.Drawing.Point(10, 10)
$calendar.MaxSelectionCount = 1
$form.Controls.Add($calendar)

$dateLabel = New-Object System.Windows.Forms.Label
$dateLabel.Location = New-Object System.Drawing.Point(10, 200)
$dateLabel.Size = New-Object System.Drawing.Size(380, 24)
$dateLabel.Font = New-Object System.Drawing.Font("Microsoft JhengHei", 11, [System.Drawing.FontStyle]::Bold)
$form.Controls.Add($dateLabel)

# --- Step 2.2: existing events list (with color swatch) + delete ---
$eventsLabel = New-Object System.Windows.Forms.Label
$eventsLabel.Text = "現有行程:"
$eventsLabel.Location = New-Object System.Drawing.Point(10, 230)
$eventsLabel.Size = New-Object System.Drawing.Size(100, 20)
$form.Controls.Add($eventsLabel)

$listBox = New-Object System.Windows.Forms.ListBox
$listBox.Location = New-Object System.Drawing.Point(10, 255)
$listBox.Size = New-Object System.Drawing.Size(380, 130)
$listBox.DrawMode = [System.Windows.Forms.DrawMode]::OwnerDrawFixed
$listBox.ItemHeight = 22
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

    $isSelected = (($e.State -band [System.Windows.Forms.DrawItemState]::Selected) -eq [System.Windows.Forms.DrawItemState]::Selected)
    $textBrush = if ($isSelected) { [System.Drawing.SystemBrushes]::HighlightText } else { [System.Drawing.SystemBrushes]::ControlText }
    $e.Graphics.DrawString($item.text, $e.Font, $textBrush, ($e.Bounds.X + 24), ($e.Bounds.Y + 3))

    $e.DrawFocusRectangle()
})

$deleteButton = New-Object System.Windows.Forms.Button
$deleteButton.Text = "刪除選取的行程"
$deleteButton.Location = New-Object System.Drawing.Point(10, 390)
$deleteButton.Size = New-Object System.Drawing.Size(150, 28)
$form.Controls.Add($deleteButton)

# --- Step 2.3: add new event (with color picker) ---
$newEventLabel = New-Object System.Windows.Forms.Label
$newEventLabel.Text = "新增:"
$newEventLabel.Location = New-Object System.Drawing.Point(10, 434)
$newEventLabel.Size = New-Object System.Drawing.Size(35, 20)
$form.Controls.Add($newEventLabel)

$colorPreview = New-Object System.Windows.Forms.Panel
$colorPreview.Location = New-Object System.Drawing.Point(50, 428)
$colorPreview.Size = New-Object System.Drawing.Size(24, 24)
$colorPreview.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
$colorPreview.BackColor = Convert-HexToColor $script:SelectedEventColor
$form.Controls.Add($colorPreview)

$colorButton = New-Object System.Windows.Forms.Button
$colorButton.Text = "選色"
$colorButton.Location = New-Object System.Drawing.Point(80, 426)
$colorButton.Size = New-Object System.Drawing.Size(45, 28)
$form.Controls.Add($colorButton)

$textBox = New-Object System.Windows.Forms.TextBox
$textBox.Location = New-Object System.Drawing.Point(130, 428)
$textBox.Size = New-Object System.Drawing.Size(175, 24)
$form.Controls.Add($textBox)

$addButton = New-Object System.Windows.Forms.Button
$addButton.Text = "新增"
$addButton.Location = New-Object System.Drawing.Point(310, 426)
$addButton.Size = New-Object System.Drawing.Size(80, 28)
$form.Controls.Add($addButton)

# ------------------------------------------------------------------
# Behavior
# ------------------------------------------------------------------
function Refresh-EventsList {
    $dateKey = "{0:yyyy-MM-dd}" -f $script:SelectedDate
    $dayName = (Get-Culture).DateTimeFormat.GetAbbreviatedDayName($script:SelectedDate.DayOfWeek)
    $dateLabel.Text = "選取日期: {0:yyyy/MM/dd} ({1})" -f $script:SelectedDate, $dayName

    $listBox.Items.Clear()
    if ($script:CurrentMonthEvents.ContainsKey($dateKey)) {
        foreach ($item in $script:CurrentMonthEvents[$dateKey]) {
            $listBox.Items.Add($item) | Out-Null
        }
    }
}

$calendar.Add_DateSelected({
    param($sender, $e)
    $script:SelectedDate = $e.Start
    $script:CurrentMonthEvents = Load-MonthEvents $script:SelectedDate
    Refresh-EventsList
})

$colorButton.Add_Click({
    $dlg = New-Object System.Windows.Forms.ColorDialog
    $dlg.Color = $colorPreview.BackColor
    $dlg.FullOpen = $true
    if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $script:SelectedEventColor = "#{0:X2}{1:X2}{2:X2}" -f $dlg.Color.R, $dlg.Color.G, $dlg.Color.B
        $colorPreview.BackColor = $dlg.Color
    }
})

$deleteButton.Add_Click({
    if ($listBox.SelectedIndex -lt 0) {
        [System.Windows.Forms.MessageBox]::Show("請先選取要刪除的行程。", "提示") | Out-Null
        return
    }
    $dateKey = "{0:yyyy-MM-dd}" -f $script:SelectedDate

    # Rebuild the list excluding the selected index so duplicate-text entries
    # are handled correctly - only the clicked item is removed.
    $remaining = @()
    for ($i = 0; $i -lt $listBox.Items.Count; $i++) {
        if ($i -ne $listBox.SelectedIndex) { $remaining += $listBox.Items[$i] }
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

$addButton.Add_Click({
    if ([string]::IsNullOrWhiteSpace($textBox.Text)) {
        return
    }
    $dateKey = "{0:yyyy-MM-dd}" -f $script:SelectedDate

    $items = @()
    if ($script:CurrentMonthEvents.ContainsKey($dateKey)) {
        $items = @($script:CurrentMonthEvents[$dateKey])
    }
    $newItem = [PSCustomObject]@{ text = $textBox.Text; color = $script:SelectedEventColor }
    $items += $newItem
    $script:CurrentMonthEvents[$dateKey] = $items

    Save-MonthEvents $script:SelectedDate $script:CurrentMonthEvents
    $textBox.Clear()
    Refresh-EventsList
    Invoke-WallpaperRefresh $script:SelectedDate
})

Refresh-EventsList
[System.Windows.Forms.Application]::Run($form)
