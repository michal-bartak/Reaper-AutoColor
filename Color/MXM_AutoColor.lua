--[[
Description: AutoColor
Version: 1.2.0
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
  - Added: Short ramps option (Options > Gradients). A gradient over few
    objects takes the first shades of a longer one, to keep neighbours close
    in colour. Default: 4.

  In existing projects, the next time the rules are applied to them, the
  default (4) will be applied. To keep the previous colours, set Options >
  Gradients > Short ramps to off before opening those projects.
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
