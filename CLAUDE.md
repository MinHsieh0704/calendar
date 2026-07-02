# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Coding guidelines

@.claude/guidelines.md

## What this is

A Windows desktop-calendar-wallpaper tool: four standalone PowerShell scripts, no build system and no package manager.

- `render-calendar-wallpaper.ps1` — draws a monthly calendar image and sets it as the desktop wallpaper (only when rendering the current real-world month). Applies the saved size/position from `data/settings.json` via a GDI+ world transform.
- `edit-calendar-settings.ps1` — interactive WinForms dialog to add/delete events **and** to set the calendar's size/position **and colors** (background, text, today-focus, plus a background photo) on the wallpaper ("桌布設定" button); saves to JSON and triggers a wallpaper refresh.
- `register-scheduled-tasks.ps1` / `unregister-scheduled-tasks.ps1` — create/remove per-user Scheduled Tasks that re-render at logon and daily at 00:05.

## Critical: duplicated shared helpers

`render-calendar-wallpaper.ps1` and `edit-calendar-settings.ps1` each define their **own copies** of `Get-MonthFilePath`, `Normalize-EventItem`, `Load-MonthEvents`, `Convert-HexToColor`, `Test-HexColor`, and the settings helpers `Get-DefaultSettings`, `Normalize-Settings`, `Load-Settings`. These are intentionally not shared. Any change to one copy (schema, default color, default settings, clamping, path logic) must be mirrored in the other, or the render and edit paths will diverge. (`Save-Settings` lives only in `edit-calendar-settings.ps1`; the render script never writes settings.)

The two scripts must live in the **same folder** — they resolve `data/` and each other via `$PSScriptRoot`.

## Data format

Events are stored one JSON file per month at `data/events-yyyy-MM.json`, keyed by `yyyy-MM-dd` date string, each value an array of `{ text, color }` objects (`color` is `#RRGGBB`). Legacy plain-string entries are still accepted on read via `Normalize-EventItem` — preserve that backward compatibility. Files are read and written as UTF-8.

Wallpaper layout and colors are stored at `data/settings.json`: `{ scalePercent (20–100), hAnchor (left|center|right), vAnchor (top|middle|bottom), offsetX, offsetY, backgroundColor, textColor, focusColor }`. Missing/invalid fields fall back to defaults (100 / center / middle / 0 / 0 / `transparent` / `#FFFFFF` / `#FF4500`); the layout defaults reproduce the original full-screen render, and the color defaults reproduce the original white-on-dark look. A missing file is treated as all-defaults.

- `backgroundColor` is either the literal `transparent` or a `#RRGGBB` solid fill. When `transparent`, the calendar is composited over a background photo instead of a solid fill; when no photo is available it falls back to the original dark `#181818`.
- `textColor` colors the month/year title and the day numbers. `focusColor` colors today's day number and is reused at reduced alpha (80/255) for the highlight bar behind it. The weekday header row (日 一 二 …) intentionally stays a fixed gray.

The background photo is a separate data file `data/base_wallpaper.img` (never part of `settings.json`, so the render script doesn't write settings). It is written two ways: the render script auto-captures the current desktop wallpaper into it (skipping our own render), and the edit dialog's "背景圖片 選擇…/清除" controls copy/remove it. `Image.FromStream` sniffs the format from content, so the fixed `.img` extension is fine.

## Runtime facts

- Scripts use `System.Windows.Forms` + `System.Drawing` (GDI+) and are invoked via `powershell.exe` (STA) in the scheduled tasks and background refresh. Avoid changes that assume a non-WinForms / non-Windows runtime.
- UI text is Traditional Chinese; the drawing font is `Microsoft JhengHei`. Keep new user-facing strings consistent.

## Verifying changes

There is no test framework. Verify by running the scripts directly, e.g. `powershell.exe -ExecutionPolicy Bypass -File render-calendar-wallpaper.ps1` (pass `-Month` to preview another month without touching the wallpaper), and by opening `edit-calendar-settings.ps1` to exercise the dialog.
