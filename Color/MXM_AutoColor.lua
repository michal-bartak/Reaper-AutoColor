--[[
Description: AutoColor
Version: 1.1.0
Author: Michal MaXyM Bartak
Links:
  GitHub https://github.com/michal-bartak/Reaper-AutoColor
About:
  # AutoColor

  Colours tracks, items, regions and markers, and sets track icons, from their
  **names**: plain substring, glob or **regular expression**.

  Each object type configured by separate set of rules. Within a set the first
  matching rule wins.

  The configuration window requires ReaImGui 0.10+.

  Config file stored in `MXM_AutoColor/config.json` under the REAPER resource
  path, outside Scripts/, to prevent overwriting on update.

  MIT licensed. Source: <https://github.com/michal-bartak/Reaper-AutoColor>
Metapackage: true
Changelog:
  - Requires Reaper 7.03 or later.
  - Added: track icons support.
  - Added: Children fill per rule selector to tracks (defaults in Options > Folders).
  - Added: new track filters: has an instrument, has a MIDI input, has receives.
  - Added: SWS import.
  - Added: autostart at startup option (configurable in Options > Startup).
  - Changed: Items column renamed to FI (force item colour).
  - Changed: Apply now, Selection and Clear act on the open tab only.
  - Fixed: Toolbar buttons toggle without the "already running" prompt.
  - Fixed: marker and region colours clear on Reaper before 7.62.
  - Fixed: rule colours reapplied after a reset by Reaper or SWS.
  - Minor layout changes.

  Config file bumped to version 4. Earlier versions of AutoColor will open it
  in read-only mode.
Provides:
  [main] /Reaper/Scripts/MXM_AutoColor/MXM_AutoColor_GUI.lua > ../MXM_AutoColor/
  [main] /Reaper/Scripts/MXM_AutoColor/MXM_AutoColor_AutoToggle.lua > ../MXM_AutoColor/
  [nomain] /Reaper/Scripts/MXM_AutoColor/MXM_AutoColor_ApplyAll.lua > ../MXM_AutoColor/
  [nomain] /Reaper/Scripts/MXM_AutoColor/MXM_AutoColor_ApplySelection.lua > ../MXM_AutoColor/
  [nomain] /Reaper/Scripts/MXM_AutoColor/MXM_AutoColor_ClearColors.lua > ../MXM_AutoColor/
  [nomain] /Reaper/Scripts/MXM_AutoColor/MXM_AutoColor_Dump.lua > ../MXM_AutoColor/
  [nomain] /Reaper/Scripts/MXM_AutoColor/MXM_AutoColor_RunTests.lua > ../MXM_AutoColor/
  [nomain] /Reaper/Scripts/MXM_AutoColor/MXM_AutoColor_Startup.lua > ../MXM_AutoColor/
  [nomain] /Reaper/Scripts/MXM_AutoColor/MXM_AutoColor_WhyThisColour.lua > ../MXM_AutoColor/
  [nomain] /Reaper/Scripts/MXM_AutoColor/lib/*.lua > ../MXM_AutoColor/lib/
  [nomain] /Reaper/Scripts/MXM_AutoColor/lib/gui/*.lua > ../MXM_AutoColor/lib/gui/
  [data] /Reaper/Data/toolbar_icons/*.png > toolbar_icons/
  [data] /Reaper/Data/toolbar_icons/150/*.png > toolbar_icons/150/
  [data] /Reaper/Data/toolbar_icons/200/*.png > toolbar_icons/200/
]]--
