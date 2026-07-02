# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Coding guidelines

@.claude/guidelines.md

## What this is

A Windows desktop-calendar-wallpaper tool: four standalone PowerShell scripts, no build system and no package manager.

- `render-calendar-wallpaper.ps1` — draws a monthly calendar image and sets it as the desktop wallpaper (only when rendering the current real-world month).
- `edit-calendar-events.ps1` — interactive WinForms dialog to add/delete events; saves to JSON and triggers a wallpaper refresh.
- `register-scheduled-tasks.ps1` / `unregister-scheduled-tasks.ps1` — create/remove per-user Scheduled Tasks that re-render at logon and daily at 00:05.

## Critical: duplicated shared helpers

`render-calendar-wallpaper.ps1` and `edit-calendar-events.ps1` each define their **own copies** of `Get-MonthFilePath`, `Normalize-EventItem`, `Load-MonthEvents`, and `Convert-HexToColor`. These are intentionally not shared. Any change to one copy (schema, default color, path logic) must be mirrored in the other, or the render and edit paths will diverge.

The two scripts must live in the **same folder** — they resolve `data/` and each other via `$PSScriptRoot`.

## Data format

Events are stored one JSON file per month at `data/events-yyyy-MM.json`, keyed by `yyyy-MM-dd` date string, each value an array of `{ text, color }` objects (`color` is `#RRGGBB`). Legacy plain-string entries are still accepted on read via `Normalize-EventItem` — preserve that backward compatibility. Files are read and written as UTF-8.

## Runtime facts

- Scripts use `System.Windows.Forms` + `System.Drawing` (GDI+) and are invoked via `powershell.exe` (STA) in the scheduled tasks and background refresh. Avoid changes that assume a non-WinForms / non-Windows runtime.
- UI text is Traditional Chinese; the drawing font is `Microsoft JhengHei`. Keep new user-facing strings consistent.

## Verifying changes

There is no test framework. Verify by running the scripts directly, e.g. `powershell.exe -ExecutionPolicy Bypass -File render-calendar-wallpaper.ps1` (pass `-Month` to preview another month without touching the wallpaper), and by opening `edit-calendar-events.ps1` to exercise the dialog.
