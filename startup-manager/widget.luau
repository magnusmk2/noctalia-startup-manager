-- Small, always-visible bar entry for opening the Startup Manager panel.

local PANEL_ID = "magnus/startup-manager:manager"

function update()
  barWidget.setGlyph("rocket")
  barWidget.setTooltip("Startup Manager")
end

function onClick()
  noctalia.togglePanel(PANEL_ID)
end
