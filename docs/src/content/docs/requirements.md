---
title: Requirements
description: The REAPER version AutoColor needs, and the ReaImGui extension for the configuration window
---

| Software | Required version | Needed for |
|---|---|---|
| REAPER | **7.03 or later** | Everything. Tested with REAPER 7.80 on macOS (Apple silicon) and Windows 10. |
| ReaImGui | **0.10 or later** | The configuration window only. |

## ReaImGui

ReaImGui is a REAPER extension that draws the AutoColor configuration window. Without it, the window does not open and AutoColor shows a message saying that ReaImGui is missing. The actions that apply or clear colours, and auto-apply, work without ReaImGui.

To install ReaImGui:

1. Open *Extensions → ReaPack → Browse packages*.
1. Search for `ReaImGui`.
1. Right-click the package and choose **Install**, then apply the change.
1. Restart REAPER.

If an older ReaImGui is installed, AutoColor asks you to update it. Update it the same way, through ReaPack, and restart REAPER.

## REAPER versions before 7.62

REAPER versions before 7.62 do not let a script find out which markers and regions are selected. On those versions, **Selection** and the **Clear…** menu's selection entry do nothing on the **Regions** and **Markers** tabs. The status line then says that REAPER 7.62 or later is needed.

To include selected markers and regions, update REAPER to 7.62 or later.

## Where to go next

- [Installation](/Reaper-AutoColor/installation/): installing through ReaPack, or copying the files by hand.
