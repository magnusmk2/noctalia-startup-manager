-- Bar icon that opens the Startup Manager panel.

local PANEL_ID = "magnus/startup-manager:manager"

function update()
  barWidget.setGlyph("rocket")
  barWidget.setTooltip(noctalia.tr("widget.tooltip"))
end

function onClick()
  noctalia.togglePanel(PANEL_ID)
end
