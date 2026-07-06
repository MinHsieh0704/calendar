# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Coding guidelines

@.claude/guidelines.md

## What this is

A Windows desktop-calendar-wallpaper tool: five standalone PowerShell scripts, no build system and no package manager.

- `render-calendar-wallpaper.ps1` — draws a **three-month** calendar image (previous / current / next), placed into three of the four cells of a **2×2 grid** per `layoutMode` (which quadrant each month takes; the fourth cell stays empty), and sets it as the desktop wallpaper (only when the center/current month is the real-world month). **Every** month shows its own events and Taiwan holiday/weekend styling (red day number + holiday name + highlight bar, from the offline `data/holidays-yyyy.json` table); the current month is marked only by a brighter title (neighbours' titles use the reduced-alpha dim color) and by today's highlight, which naturally lands in it. Each month's day cells are sized to fill its panel using just the week-rows that month spans (4–6), so short months get taller cells. Applies the saved size/position from `data/settings.json` via a GDI+ world transform.
- `edit-calendar-settings.ps1` — interactive WinForms dialog to add/edit/delete events (each event can be marked **已完成/done** via a checkbox in the edit dialog) **and** to set the calendar's size/position, **colors** (background, text, today-focus, holiday-focus, done, plus a background photo), **and the three-month layout arrangement** ("排版方式") on the wallpaper ("桌布設定" button); saves to JSON and triggers a wallpaper refresh.
- `update-holidays.ps1` — **run on a machine WITH internet**; downloads the Taiwan holiday table for the current + next year into `data/holidays-yyyy.json`. The offline render machine only reads those files (render itself never touches the network), so run this here and ship/commit the JSON.
- `register-scheduled-tasks.ps1` / `unregister-scheduled-tasks.ps1` — create/remove per-user Scheduled Tasks that re-render at logon and daily at 00:05.

## Critical: duplicated shared helpers

`render-calendar-wallpaper.ps1` and `edit-calendar-settings.ps1` each define their **own copies** of `Get-MonthFilePath`, `Normalize-EventItem`, `Load-MonthEvents`, `Convert-HexToColor`, `Test-HexColor`, the per-day-color helpers `Get-DayColorsFilePath`, `Load-DayColors`, and the settings helpers `Get-DefaultSettings`, `Normalize-Settings`, `Load-Settings`. These are intentionally not shared. Any change to one copy (schema, default color, default settings, clamping, path logic) must be mirrored in the other, or the render and edit paths will diverge. (`Save-Settings`, `Save-MonthEvents`, and `Save-DayColors` live only in `edit-calendar-settings.ps1`; the render script never writes settings, events, or day colors. `Load-Holidays` lives only in `render-calendar-wallpaper.ps1` — the edit dialog never reads the holiday table, so it is deliberately not duplicated.)

The two scripts must live in the **same folder** — they resolve `data/` and each other via `$PSScriptRoot`.

## Data format

Events are stored one JSON file per month at `data/events-yyyy-MM.json`, keyed by `yyyy-MM-dd` date string, each value an array of `{ text, color, done }` objects (`color` is `#RRGGBB`; `done` is a bool marking the event completed). Legacy plain-string entries and older `{ text, color }` objects without `done` are still accepted on read via `Normalize-EventItem` (which defaults `done` to `false`) — preserve that backward compatibility. Completed events (`done=true`) are drawn in the settings' `doneColor` instead of their own color and struck through (both on the rendered wallpaper and in the edit dialog's list). Files are read and written as UTF-8.

Per-day background colors are stored one JSON file per month at `data/day-colors-yyyy-MM.json`, a flat map of `yyyy-MM-dd` → `#RRGGBB`. The render fills that day's whole cell with the color at the very bottom of the cell's z-order — under the grid line, the today/holiday highlight bar, the holiday name and the events — so it reads as the day's background (an opaque fill; over a `transparent` background it covers the photo in that cell). Malformed hex entries and missing files are ignored (no fill). Set/cleared per selected date via the "此日背景色 設定/清除" controls in `edit-calendar-settings.ps1`; the file is deleted once its last color is removed. Like events, it is personal data and stays local (`.gitignore`'d under `data/*`).

Wallpaper layout and colors are stored at `data/settings.json`: `{ scalePercent (20–100), hAnchor (left|center|right), vAnchor (top|middle|bottom), offsetX, offsetY, backgroundColor, textColor, focusColor, holidayColor, doneColor, layoutMode (1–4) }`. Missing/invalid fields fall back to defaults (100 / center / middle / 0 / 0 / `transparent` / `#FFFFFF` / `#FF4500` / `#E53935` / `#9E9E9E` / `1`); the size/position defaults reproduce the original full-screen positioning, and the color defaults reproduce the original white-on-dark look. A missing file is treated as all-defaults.

- `backgroundColor` is either the literal `transparent` or a `#RRGGBB` solid fill. When `transparent`, the calendar is composited over a background photo instead of a solid fill; when no photo is available it falls back to the original dark `#181818`.
- `layoutMode` picks which three of the four 2×2 quadrants the months occupy (see the layout block in `render-calendar-wallpaper.ps1`); prev + current always share the top row (or prev sits alone up top), and one quadrant is left empty: `1` next month bottom-left, `2` next month bottom-right (under current), `3` prev month alone top-left, `4` prev month alone top-right. The current month is always the panel with the brighter title. All four arrangements use the same half-size quadrants, so they share one set of font sizes / spacing and cap each day at 2 event lines. The edit dialog's "排版方式" dropdown sets it. Keep the mode numbering, the dropdown labels in `edit-calendar-settings.ps1`, and this list in sync.
- `textColor` colors the month/year title and the day numbers. `focusColor` colors today's day number and is reused at reduced alpha (80/255) for the highlight bar behind it. `holidayColor` does the same (day number + holiday-name label + reduced-alpha highlight bar) for holidays and weekends. `doneColor` (default gray `#9E9E9E`) colors the text of events marked completed (`done=true`), overriding their own per-event color. The weekday header row (日 一 二 …) intentionally stays a fixed gray. Today's styling takes precedence over the holiday styling when a day is both.

The background photo is a separate data file `data/base_wallpaper.img` (never part of `settings.json`, so the render script doesn't write settings). It is written two ways: the render script auto-captures the current desktop wallpaper into it (skipping our own render), and the edit dialog's "背景圖片 選擇…/清除" controls copy/remove it. `Image.FromStream` sniffs the format from content, so the fixed `.img` extension is fine.

Holiday data lives one file per year at `data/holidays-yyyy.json`, the raw [TaiwanCalendar](https://github.com/ruyut/TaiwanCalendar) array of `{ date:"yyyyMMdd", week, isHoliday, description }` (source: `https://cdn.jsdelivr.net/gh/ruyut/TaiwanCalendar/data/YYYY.json`). `update-holidays.ps1` fetches it; `render-calendar-wallpaper.ps1`'s `Load-Holidays` reads it offline into a `yyyy-MM-dd → {isHoliday, description}` map. A day is holiday-styled when its record has `isHoliday=true` (so a make-up workday **補班**, `isHoliday=false`, is correctly *not* highlighted even though it falls on a weekend); the `description` supplies the name label. When the year's file is missing, the render degrades to a plain weekend rule (Sun/Sat columns). Unlike the other data files, `data/holidays-*.json` is **committed** (`.gitignore` re-includes it) so the offline machine receives it.

## Runtime facts

- Scripts use `System.Windows.Forms` + `System.Drawing` (GDI+) and are invoked via `powershell.exe` (STA) in the scheduled tasks and background refresh. Avoid changes that assume a non-WinForms / non-Windows runtime.
- UI text is Traditional Chinese; the drawing font is `Microsoft JhengHei`. Keep new user-facing strings consistent.

## Verifying changes

There is no test framework. Verify by running the scripts directly, e.g. `powershell.exe -ExecutionPolicy Bypass -File render-calendar-wallpaper.ps1` (pass `-Month` to preview another month without touching the wallpaper — e.g. `-Month 2026-02-01` shows the 春節 holidays), and by opening `edit-calendar-settings.ps1` to exercise the dialog. Rendering a year whose `data/holidays-yyyy.json` is absent exercises the weekend-only fallback. Scripts are UTF-8 **with BOM** so Windows PowerShell parses the Traditional Chinese correctly; keep the BOM when creating/editing `.ps1` files (`.cmd` launchers stay ASCII-only and BOM-less).
