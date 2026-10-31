-- Enumerate startup sources and manage user XDG Autostart entries and user
-- systemd services. System services and compositor config remain view-only.

local selectedCategory = "apps"
local query = ""
local expanded = {}
local collapsedAppScopes = { user = false, system = true }
local showAddApps = false
local appQuery = ""
local availableApps = {}
local appScanPaths = {}
local appScanNext = 1
local appScanPending = 0
local appScanGeneration = 0
local appScanLoading = false
local appsScanned = false
local actionBusy = {}
local actionStatus = ""
local writeNonce = 0
local launchOptionDrafts = {}
local editingLaunchOptions = {}
local items = {}
local scanErrors = {}
local scanned = false
local scanning = false
local scanProgress = ""
local lastScanned = ""
local sortMode = "name"
local scanGeneration = 0

local categories = {
  { id = "apps", label = "Apps", heading = "Applications", description = "Desktop entries launched at sign-in through XDG Autostart." },
  { id = "user_services", label = "User services", heading = "User services", description = "systemd services configured for your user session." },
  { id = "hyprland", label = "Hyprland", heading = "Hyprland startup", description = "Commands in your Hyprland Lua startup configuration." },
  { id = "system_services", label = "System services", heading = "System services", description = "Enabled system-wide systemd services. These are read-only here." },
}

local function contains(haystack, needle)
  return string.find(string.lower(haystack or ""), string.lower(needle or ""), 1, true) ~= nil
end

local function categoryFor(id)
  for _, category in ipairs(categories) do
    if category.id == id then return category end
  end
  return categories[1]
end

local function matches(item)
  if item.category ~= selectedCategory then return false end
  if query == "" then return true end
  return contains(item.name, query)
    or contains(item.kind, query)
    or contains(item.trigger, query)
    or contains(item.source, query)
    or contains(item.location, query)
    or contains(item.command, query)
end

local function parseDesktopEntry(contents)
  local fields = {}
  local inDesktopEntry = false
  for line in string.gmatch(contents or "", "[^\r\n]+") do
    if line == "[Desktop Entry]" then
      inDesktopEntry = true
    elseif string.sub(line, 1, 1) == "[" and inDesktopEntry then
      break
    elseif inDesktopEntry then
      local key, value = line:match("^([%w%-]+)=(.*)$")
      if key ~= nil then fields[key] = value end
    end
  end
  return fields
end

local function setDesktopEntryValue(contents, key, value)
  local output = {}
  local inDesktopEntry = false
  local found = false
  for line in string.gmatch((contents or "") .. "\n", "(.-)\n") do
    if line == "[Desktop Entry]" then
      inDesktopEntry = true
      table.insert(output, line)
    elseif string.sub(line, 1, 1) == "[" then
      if inDesktopEntry and not found then
        table.insert(output, key .. "=" .. value)
        found = true
      end
      inDesktopEntry = false
      table.insert(output, line)
    else
      local existingKey = line:match("^([%w%-]+)=")
      if inDesktopEntry and existingKey == key then
        table.insert(output, key .. "=" .. value)
        found = true
      else
        table.insert(output, line)
      end
    end
  end
  if inDesktopEntry and not found then table.insert(output, key .. "=" .. value) end
  if not found and not inDesktopEntry then
    table.insert(output, 1, "[Desktop Entry]")
    table.insert(output, 2, key .. "=" .. value)
  end
  local result = table.concat(output, "\n")
  if string.sub(contents or "", -1) ~= "\n" then result = result:gsub("\n$", "") end
  return result
end

local function writeAtomically(path, contents)
  local temporary
  repeat
    writeNonce += 1
    temporary = path .. ".startup-manager-" .. tostring(os.time()) .. "-" .. tostring(writeNonce) .. ".tmp"
  until not noctalia.fileExists(temporary)
  local written, writeError = noctalia.writeFile(temporary, contents)
  if not written then return false, writeError end
  local renamed, renameError = noctalia.renameFile(temporary, path)
  if not renamed then
    noctalia.removeFile(temporary)
    return false, renameError
  end
  return true
end

local function boolValue(value)
  return string.lower(value or "") == "true"
end

local function composeExec(baseCommand, launchOptions)
  if (baseCommand or "") == "" and (launchOptions or "") ~= "" then
    return nil, "This application entry has no launch command to add options to."
  end
  local tokens = {}
  for token in string.gmatch(launchOptions or "", "%S+") do
    if not token:match("^[%w%._/:=+,% -]+$") then
      return nil, "Use simple, space-separated application options without quotes or shell syntax."
    end
    table.insert(tokens, token)
  end
  if #tokens == 0 then return baseCommand, nil end

  local additions = table.concat(tokens, " ")
  local beforePlaceholder, placeholderAndRest = (baseCommand or ""):match("^(.-)(%s+%%[fFuU].*)$")
  if beforePlaceholder ~= nil then
    return beforePlaceholder .. " " .. additions .. placeholderAndRest, nil
  end
  return (baseCommand or "") .. " " .. additions, nil
end

local function readAutostartEntries()
  local found = {}
  local ordered = {}
  local home = noctalia.getenv("HOME") or "~"
  local userConfigHome = noctalia.getenv("XDG_CONFIG_HOME") or (home .. "/.config")
  local userDir = userConfigHome .. "/autostart"
  local systemDirs = {}
  local configDirs = noctalia.getenv("XDG_CONFIG_DIRS") or "/etc/xdg"
  for dir in string.gmatch(configDirs .. ":", "(.-):") do
    if dir ~= "" then table.insert(systemDirs, dir .. "/autostart") end
  end

  local function readDirectory(dir, isUser)
    local filenames = noctalia.listDir(dir)
    if type(filenames) ~= "table" then return end
    for _, filename in ipairs(filenames) do
      if string.sub(filename, -8) == ".desktop" and (isUser or found[filename] == nil) then
        local path = dir .. "/" .. filename
        local contents = noctalia.readFile(path)
        if type(contents) == "string" then
          local fields = parseDesktopEntry(contents)
          if fields.Name ~= nil then
            local enabled = not boolValue(fields.Hidden)
              and string.lower(fields["X-GNOME-Autostart-enabled"] or "true") ~= "false"
            local item = {
              id = "autostart:" .. filename,
              category = "apps",
              name = fields.Name,
              icon = "apps",
              kind = "Application",
              trigger = fields["X-GNOME-Autostart-Delay"] and ("At sign-in · delayed " .. fields["X-GNOME-Autostart-Delay"] .. "s") or "At sign-in",
              source = isUser and "User XDG Autostart" or "System XDG Autostart",
              scope = isUser and "user" or "system",
              location = path,
              command = fields.Exec or "",
              baseCommand = fields["X-Noctalia-Startup-Manager-Original-Exec"] or fields.Exec or "",
              launchOptions = fields["X-Noctalia-Startup-Manager-Args"] or "",
              description = fields.Comment,
              enabled = enabled,
              running = nil,
              hidden = boolValue(fields.NoDisplay),
              readOnly = not isUser,
              readOnlyLabel = isUser and nil or "System entry · view only",
            }
            if fields.TryExec ~= nil and fields.TryExec ~= "" then
              local executable = fields.TryExec:match("^%s*([^%s]+)")
              if executable ~= nil and not noctalia.fileExists(executable) and not noctalia.commandExists(executable) then
                item.warning = "The TryExec program was not found on PATH."
              end
            end
            if found[filename] == nil then table.insert(ordered, filename) end
            found[filename] = item
          end
        end
      end
    end
  end

  readDirectory(userDir, true)
  for _, dir in ipairs(systemDirs) do readDirectory(dir, false) end
  local entries = {}
  for _, filename in ipairs(ordered) do
    local item = found[filename]
    if item ~= nil then table.insert(entries, item) end
  end
  return entries
end

local function readHyprlandEntries()
  local entries = {}
  local home = noctalia.getenv("HOME") or "~"
  local configHome = noctalia.getenv("XDG_CONFIG_HOME") or (home .. "/.config")
  local path = configHome .. "/hypr/config/autostart.lua"
  local contents = noctalia.readFile(path)
  if type(contents) ~= "string" then return entries end

  local lineNumber = 0
  for line in string.gmatch(contents, "[^\r\n]+") do
    lineNumber += 1
    local code = line:match("^%s*(.*)$") or line
    local command
    if not code:match("^%-%-") then
      command = code:match('hl%.exec_cmd%(%s*"(.-)"%s*%)')
        or code:match("hl%.exec_cmd%(%s*'(.-)'%s*%)")
    end
    if command ~= nil then
      table.insert(entries, {
        id = "hyprland:" .. tostring(lineNumber),
        category = "hyprland",
        name = command,
        icon = "terminal-2",
        kind = "Hyprland command",
        trigger = "When Hyprland starts",
        source = "Hyprland Lua configuration",
        location = path .. ":" .. tostring(lineNumber),
        command = command,
        enabled = true,
        running = nil,
        readOnly = true,
        readOnlyLabel = "Hyprland config · view only",
      })
    end
  end
  return entries
end

local function parseUnitFiles(output)
  local states = {}
  for line in string.gmatch(output or "", "[^\r\n]+") do
    local unit, state = line:match("^%s*(%S+) +(%S+)")
    if unit ~= nil and unit:sub(-8) == ".service" then states[unit] = state end
  end
  return states
end

local function parseActiveUnits(output)
  local active = {}
  local unitDescriptions = {}
  local activeDescriptions = {}
  for line in string.gmatch(output or "", "[^\r\n]+") do
    local unit, _load, state, _sub, description = line:match("^%s*(%S+)%s+(%S+)%s+(%S+)%s+(%S+)%s*(.-)%s*$")
    if unit ~= nil then
      active[unit] = state == "active" or state == "activating"
      unitDescriptions[unit] = description
      if description ~= "" then activeDescriptions[string.lower(description)] = active[unit] end
    end
  end
  return active, unitDescriptions, activeDescriptions
end

local function isEnabledState(state)
  return state == "enabled" or state == "enabled-runtime" or state == "linked" or state == "linked-runtime"
end

local function unitDisplayName(unit)
  return (unit:gsub("%.service$", ""):gsub("[%-%_]+", " "))
end

local function appendUnitEntries(scope, unitFilesOutput, activeOutput, target, runtimeAvailable)
  local states = parseUnitFiles(unitFilesOutput)
  local active, unitDescriptions, activeDescriptions = parseActiveUnits(activeOutput)
  local home = noctalia.getenv("HOME") or "~"
  local localUnits = {}
  if scope == "user" then
    local configHome = noctalia.getenv("XDG_CONFIG_HOME") or (home .. "/.config")
    local names = noctalia.listDir(configHome .. "/systemd/user")
    if type(names) == "table" then
      for _, name in ipairs(names) do
        if name:sub(-8) == ".service" then localUnits[name] = true end
      end
    end
  end

  local names = {}
  for unit, state in pairs(states) do
    if unit:sub(1, 4) ~= "app-" and (isEnabledState(state) or (scope == "user" and localUnits[unit])) then
      names[unit] = true
    end
  end
  for unit in pairs(localUnits) do names[unit] = true end

  local units = {}
  for unit in pairs(names) do table.insert(units, unit) end
  table.sort(units)
  for _, unit in ipairs(units) do
    local state = states[unit] or "unknown"
    local isEnabled = isEnabledState(state)
    local isRunning = nil
    if runtimeAvailable then isRunning = active[unit] == true end
    local enableable = state == "enabled" or state == "enabled-runtime" or state == "disabled"
      or state == "disabled-runtime" or state == "linked" or state == "linked-runtime"
    table.insert(target, {
      id = "systemd-" .. scope .. ":" .. unit,
      category = scope == "user" and "user_services" or "system_services",
      name = unitDisplayName(unit),
      icon = scope == "user" and "user-cog" or "settings-cog",
      kind = scope == "user" and "systemd user service" or "systemd system service",
      trigger = scope == "user" and "User service manager" or "System service manager",
      source = "systemd · " .. state,
      location = unit,
      description = unitDescriptions[unit],
      enabled = isEnabled,
      running = isRunning,
      readOnly = scope == "system" or not enableable,
      readOnlyLabel = scope == "system" and "System service · view only" or (not enableable and "Static service · view only" or nil),
      unit = unit,
      scope = scope,
    })
  end
  return activeDescriptions
end

local render
local refreshInventory

refreshInventory = function()
  scanGeneration += 1
  local generation = scanGeneration
  scanning = true
  scanProgress = "Reading systemd service state…"
  scanErrors = {}
  items = readAutostartEntries()
  for _, item in ipairs(readHyprlandEntries()) do table.insert(items, item) end
  render()

  local results = {}
  local pending = 4
  local function received(key, result)
    if generation ~= scanGeneration then return end
    results[key] = result
    pending -= 1
    scanProgress = "Read " .. key:gsub("-", " ") .. " · " .. tostring(pending) .. " queries left"
    render()
    if pending > 0 then return end

    local ok, errorMessage = pcall(function()
      local combined = items
      local activeDescriptions = {}
      for _, scope in ipairs({ "user", "system" }) do
        local unitFiles = results[scope .. "-files"]
        local activeUnits = results[scope .. "-active"]
        if unitFiles == nil or unitFiles.exitCode ~= 0 then
          table.insert(scanErrors, (scope == "user" and "User services" or "System services") .. " could not be read.")
        else
          local runtimeAvailable = activeUnits ~= nil and activeUnits.exitCode == 0
          if not runtimeAvailable then
            table.insert(scanErrors, (scope == "user" and "User service" or "System service") .. " running state could not be read.")
          end
          local activeOutput = runtimeAvailable and activeUnits.stdout or ""
          local descriptions = appendUnitEntries(scope, unitFiles.stdout, activeOutput, combined, runtimeAvailable)
          for description, isActive in pairs(descriptions) do
            if isActive then activeDescriptions[description] = true end
          end
        end
      end
      for _, item in ipairs(combined) do
        if item.category == "apps" then
          local state = activeDescriptions[string.lower(item.name)]
          if state == true then item.running = true end
        end
      end
      items = combined
    end)

    scanning = false
    if ok then
      scanned = true
      lastScanned = os.date("%H:%M")
      scanProgress = ""
    else
      scanProgress = "Scan failed"
      table.insert(scanErrors, "Could not process startup inventory: " .. tostring(errorMessage))
    end
    render()
  end

  for _, scope in ipairs({ "user", "system" }) do
    local prefix = scope == "user" and "systemctl --user" or "systemctl"
    local fileCommand = prefix .. " list-unit-files --type=service --no-legend --no-pager --plain"
    if not noctalia.runAsync(fileCommand, function(result) received(scope .. "-files", result) end, 10000) then
      received(scope .. "-files", { exitCode = 1, stdout = "" })
    end

    local activeCommand = prefix .. " list-units --type=service --state=active --no-legend --no-pager --plain --full"
    if not noctalia.runAsync(activeCommand, function(result) received(scope .. "-active", result) end, 10000) then
      received(scope .. "-active", { exitCode = 1, stdout = "" })
    end
  end
end

local function startAppScan(forceRefresh)
  if appScanLoading then return end
  if appsScanned and not forceRefresh then
    render()
    return
  end
  appScanGeneration += 1
  local generation = appScanGeneration
  availableApps = {}
  appScanPaths = {}
  appScanNext = 1
  appScanPending = 0
  appScanLoading = true
  local home = noctalia.getenv("HOME") or "~"
  local dataHome = noctalia.getenv("XDG_DATA_HOME") or (home .. "/.local/share")
  local dataDirs = { dataHome }
  local systemDataDirs = noctalia.getenv("XDG_DATA_DIRS") or "/usr/local/share:/usr/share"
  for dir in string.gmatch(systemDataDirs .. ":", "(.-):") do
    if dir ~= "" and dir ~= dataHome then table.insert(dataDirs, dir) end
  end

  local seenNames = {}
  for _, dir in ipairs(dataDirs) do
    local appDir = dir .. "/applications"
    local filenames = noctalia.listDir(appDir)
    if type(filenames) == "table" then
      for _, filename in ipairs(filenames) do
        if filename:sub(-8) == ".desktop" and not seenNames[filename] then
          seenNames[filename] = true
          table.insert(appScanPaths, appDir .. "/" .. filename)
        end
      end
    end
  end

  local pump
  local function finishIfReady()
    if appScanNext > #appScanPaths and appScanPending == 0 and appScanLoading then
      table.sort(availableApps, function(a, b) return string.lower(a.name) < string.lower(b.name) end)
      appScanLoading = false
      appsScanned = true
      appScanPaths = {}
      appScanNext = 1
      render()
    end
  end
  pump = function()
    if generation ~= appScanGeneration then return end
    while appScanPending < 4 and appScanNext <= #appScanPaths do
      local path = appScanPaths[appScanNext]
      appScanNext += 1
      appScanPending += 1
      local accepted = noctalia.readFileAsync(path, function(contents)
        if generation ~= appScanGeneration then return end
        appScanPending -= 1
        if type(contents) == "string" then
          local fields = parseDesktopEntry(contents)
          if fields.Type == "Application" and fields.Name ~= nil
            and not boolValue(fields.Hidden) and not boolValue(fields.NoDisplay) then
            table.insert(availableApps, {
              id = path:match("([^/]+)$"),
              name = fields.Name,
              path = path,
            })
          end
        end
        pump()
      end)
      if not accepted then appScanPending -= 1; break end
    end
    finishIfReady()
  end
  pump()
end

local function addApplication(app)
  local home = noctalia.getenv("HOME") or "~"
  local configHome = noctalia.getenv("XDG_CONFIG_HOME") or (home .. "/.config")
  local destination = configHome .. "/autostart/" .. app.id
  for _, item in ipairs(items) do
    if item.category == "apps" and item.location == destination then
      actionStatus = item.enabled and (app.name .. " is already set to start at login.") or (app.name .. " is already listed; enable it in Apps.")
      render()
      return
    end
  end
  if noctalia.fileExists(destination) then
    actionStatus = "Already exists: " .. destination
    render()
    return
  end
  local sourceContents, sourceError = noctalia.readFile(app.path)
  if type(sourceContents) ~= "string" then
    actionStatus = "Could not read " .. app.path .. ": " .. tostring(sourceError or "unknown error")
    render()
    return
  end
  local sourceFields = parseDesktopEntry(sourceContents)
  if sourceFields.Type ~= "Application" or sourceFields.Name == nil
    or boolValue(sourceFields.Hidden) or boolValue(sourceFields.NoDisplay) then
    actionStatus = app.name .. " is no longer available as an application entry. Refresh the app list."
    render()
    return
  end
  local created, createError = noctalia.mkdirAll(configHome .. "/autostart")
  if not created then
    actionStatus = "Could not create the user autostart folder: " .. tostring(createError or "unknown error")
    render()
    return
  end
  local content = setDesktopEntryValue(sourceContents, "X-GNOME-Autostart-enabled", "true")
  local written, writeError = writeAtomically(destination, content)
  if not written then
    actionStatus = "Could not add " .. app.name .. ": " .. tostring(writeError or "unknown error")
    render()
    return
  end
  showAddApps = false
  appQuery = ""
  actionStatus = app.name .. " will start at your next login."
  refreshInventory()
end

local function setItemEnabled(item, enabled)
  if item.readOnly or actionBusy[item.id] then return end
  if item.category == "apps" and item.scope == "user" then
    local original, readError = noctalia.readFile(item.location)
    if type(original) ~= "string" then
      actionStatus = "Could not read " .. item.location .. ": " .. tostring(readError or "unknown error")
      render()
      return
    end
    local updated = setDesktopEntryValue(original, "X-GNOME-Autostart-enabled", enabled and "true" or "false")
    if enabled then updated = setDesktopEntryValue(updated, "Hidden", "false") end
    local written, writeError = writeAtomically(item.location, updated)
    if not written then
      actionStatus = "Could not update " .. item.name .. ": " .. tostring(writeError or "unknown error")
      render()
      return
    end
    actionStatus = item.name .. (enabled and " will start at your next login." or " will no longer start at your next login.")
    refreshInventory()
    return
  end
  if item.category == "user_services" and item.scope == "user" then
    actionBusy[item.id] = true
    actionStatus = (enabled and "Enabling " or "Disabling ") .. item.unit .. "…"
    render()
    local operation = enabled and "enable" or "disable"
    local accepted = noctalia.runAsync({ "systemctl", "--user", operation, item.unit }, function(result)
      actionBusy[item.id] = nil
      if result.exitCode ~= 0 then
        actionStatus = result.stderr ~= "" and result.stderr or ("Could not " .. operation .. " " .. item.unit .. ".")
        render()
        return
      end
      actionStatus = item.unit .. (enabled and " will start with your user session." or " will no longer start with your user session.")
      refreshInventory()
    end, 10000)
    if not accepted then
      actionBusy[item.id] = nil
      actionStatus = "Could not start systemctl."
      render()
    end
  end
end

local function saveLaunchOptions(item)
  local options = launchOptionDrafts[item.id] or ""
  local baseCommand = item.baseCommand or item.command or ""
  local command, validationError = composeExec(baseCommand, options)
  if command == nil then
    actionStatus = validationError
    render()
    return
  end
  local original, readError = noctalia.readFile(item.location)
  if type(original) ~= "string" then
    actionStatus = "Could not read " .. item.location .. ": " .. tostring(readError or "unknown error")
    render()
    return
  end
  local updated = setDesktopEntryValue(original, "X-Noctalia-Startup-Manager-Original-Exec", baseCommand)
  updated = setDesktopEntryValue(updated, "X-Noctalia-Startup-Manager-Args", options)
  updated = setDesktopEntryValue(updated, "Exec", command)
  local written, writeError = writeAtomically(item.location, updated)
  if not written then
    actionStatus = "Could not update launch options for " .. item.name .. ": " .. tostring(writeError or "unknown error")
    render()
    return
  end
  editingLaunchOptions[item.id] = nil
  launchOptionDrafts[item.id] = nil
  actionStatus = options == "" and (item.name .. " will use its original launch command.")
    or (item.name .. " will start with options: " .. options)
  refreshInventory()
end

local function categoryButton(category, count)
  return ui.button({
    text = category.label .. "  " .. tostring(count),
    variant = selectedCategory == category.id and "primary" or "outline",
    controlSize = "sm",
    onClick = function()
      selectedCategory = category.id
      render()
    end,
  })
end

local function statusLabel(item)
  if item.running == true then
    return ui.label({ text = "●  Running now", color = "primary", fontSize = 12 })
  elseif item.running == false then
    return ui.label({ text = "○  Not running", color = "on_surface_variant", fontSize = 12 })
  end
  return ui.label({ text = "Runtime status not tracked", color = "on_surface_variant", fontSize = 11 })
end

local function itemCard(item)
  local detailsOpen = expanded[item.id] == true
  local startupState = item.enabled and "Enabled at startup" or "Disabled at startup"
  local children = {
    ui.row({ align = "center", gap = 12 }, {
      ui.glyph({ name = item.icon, size = 19, color = "on_surface_variant" }),
      ui.column({ gap = 3, flexGrow = 1 }, {
        ui.label({ text = item.name, fontWeight = "bold", color = "on_surface" }),
        ui.label({ text = item.kind .. " · " .. item.trigger, fontSize = 12, color = "on_surface_variant", maxLines = 2 }),
      }),
      statusLabel(item),
    }),
    ui.row({ align = "center", gap = 10, justify = "space_between" }, {
      ui.label({ text = startupState, fontSize = 12, fontWeight = "medium", color = item.enabled and "primary" or "on_surface_variant" }),
      item.readOnly and ui.label({ text = item.readOnlyLabel or "View only", fontSize = 11, color = "on_surface_variant" })
        or ui.button({
          text = actionBusy[item.id] and "Working…" or (item.enabled and "Disable" or "Enable"),
          variant = item.enabled and "outline" or "primary",
          controlSize = "sm",
          enabled = not actionBusy[item.id],
          onClick = function() setItemEnabled(item, not item.enabled) end,
        }),
    }),
    ui.row({ align = "center", justify = "space_between" }, {
      ui.label({ text = item.source, fontSize = 11, color = "on_surface_variant", flexGrow = 1 }),
      ui.button({
        text = detailsOpen and "Hide details" or "Details",
        variant = "ghost",
        controlSize = "sm",
        onClick = function()
          expanded[item.id] = not detailsOpen
          render()
        end,
      }),
    }),
  }

  if detailsOpen then
    table.insert(children, ui.separator({ orientation = "horizontal" }))
    table.insert(children, ui.label({ text = "Source", fontSize = 11, fontWeight = "bold", color = "on_surface_variant" }))
    table.insert(children, ui.label({ text = item.location or "Unknown", fontSize = 12, color = "on_surface", maxLines = 2 }))
    if item.command ~= nil and item.command ~= "" then
      table.insert(children, ui.label({ text = "Command: " .. item.command, fontSize = 11, color = "on_surface_variant", maxLines = 3 }))
    end
    if item.category == "apps" and item.scope == "user" then
      if editingLaunchOptions[item.id] then
        table.insert(children, ui.label({ text = "Application-specific launch options", fontSize = 11, fontWeight = "bold", color = "on_surface_variant" }))
        table.insert(children, ui.input({
          key = "launch-options-" .. item.id,
          value = launchOptionDrafts[item.id] or item.launchOptions or "",
          placeholder = "For Steam, try -silent",
          controlSize = "sm",
          onChange = function(value) launchOptionDrafts[item.id] = value or "" end,
          onSubmit = function() saveLaunchOptions(item) end,
        }))
        table.insert(children, ui.label({ text = "Options are specific to each app. Use simple space-separated flags; shell syntax and quoted values are not supported.", fontSize = 10, color = "on_surface_variant", maxLines = 2 }))
        table.insert(children, ui.row({ gap = 8, justify = "end" }, {
          ui.button({ text = "Cancel", variant = "ghost", controlSize = "sm", onClick = function() editingLaunchOptions[item.id] = nil; launchOptionDrafts[item.id] = nil; render() end }),
          ui.button({ text = "Save options", variant = "primary", controlSize = "sm", onClick = function() saveLaunchOptions(item) end }),
        }))
      else
        table.insert(children, ui.row({ align = "center", justify = "space_between" }, {
          ui.column({ gap = 2, flexGrow = 1 }, {
            ui.label({ text = "Launch options", fontSize = 11, fontWeight = "bold", color = "on_surface_variant" }),
            ui.label({ text = item.launchOptions ~= "" and item.launchOptions or "None", fontSize = 11, color = "on_surface" }),
          }),
          ui.button({ text = "Edit options", variant = "outline", controlSize = "sm", onClick = function()
            launchOptionDrafts[item.id] = item.launchOptions or ""
            editingLaunchOptions[item.id] = true
            render()
          end }),
        }))
      end
    end
    if item.description ~= nil and item.description ~= "" then
      table.insert(children, ui.label({ text = item.description, fontSize = 12, color = "on_surface_variant", maxLines = 3 }))
    end
    if item.warning ~= nil then
      table.insert(children, ui.label({ text = item.warning, fontSize = 11, color = "error", maxLines = 2 }))
    end
    table.insert(children, ui.label({ text = "Startup changes apply at your next login. Disabling a running service does not stop it now.", fontSize = 11, color = "on_surface_variant", maxLines = 2 }))
  end

  return ui.column({
    key = "startup-item-" .. item.id,
    gap = 10,
    padding = 12,
    fill = "surface_container",
    radius = 10,
    border = "outline_variant",
    borderWidth = 1,
  }, children)
end

render = function()
  local category = categoryFor(selectedCategory)
  local visible = {}
  local categoryCounts = {}
  local enabledCount = 0
  local runningCount = 0
  for _, item in ipairs(items) do
    categoryCounts[item.category] = (categoryCounts[item.category] or 0) + 1
    if item.category == selectedCategory and matches(item) then
      table.insert(visible, item)
      if item.enabled then enabledCount += 1 end
      if item.running == true then runningCount += 1 end
    end
  end
  table.sort(visible, function(a, b)
    if sortMode == "enabled" and a.enabled ~= b.enabled then return a.enabled end
    return string.lower(a.name) < string.lower(b.name)
  end)

  local body = {
    ui.row({ align = "center", justify = "space_between" }, {
      ui.column({ gap = 3, flexGrow = 1 }, {
        ui.label({ text = "Startup", fontSize = 20, fontWeight = "bold", color = "primary" }),
        ui.label({ text = "What starts automatically, and how", fontSize = 12, color = "on_surface_variant" }),
      }),
      ui.button({
        text = "Add application",
        variant = "outline",
        controlSize = "sm",
        visible = selectedCategory == "apps" and not showAddApps,
        onClick = function()
          showAddApps = true
          appQuery = ""
          actionStatus = ""
          startAppScan()
          render()
        end,
      }),
      ui.button({ text = scanning and "Scanning…" or "Refresh", variant = "outline", controlSize = "sm", enabled = not scanning, onClick = function() refreshInventory() end }),
      ui.button({ glyph = "x", variant = "ghost", tooltip = "Close", onClick = function() panel.close() end }),
    }),
    ui.row({ gap = 6, align = "center" }, (function()
      local buttons = {}
      for _, tab in ipairs(categories) do table.insert(buttons, categoryButton(tab, categoryCounts[tab.id] or 0)) end
      return buttons
    end)()),
    ui.input({ key = "startup-search", value = query, placeholder = "Search " .. string.lower(category.heading), controlSize = "md", onChange = "onSearch" }),
    ui.row({ align = "center", justify = "space_between" }, {
      ui.label({ text = category.description, fontSize = 12, color = "on_surface_variant", maxLines = 2, flexGrow = 1 }),
      ui.button({ text = sortMode == "name" and "Name A–Z" or "Enabled first", variant = "ghost", controlSize = "sm", onClick = function()
        sortMode = sortMode == "name" and "enabled" or "name"
        render()
      end }),
    }),
    ui.label({ text = tostring(#visible) .. " shown · " .. tostring(enabledCount) .. " enabled · " .. tostring(runningCount) .. " running" .. (lastScanned ~= "" and (" · refreshed " .. lastScanned) or ""), fontSize = 11, color = "on_surface_variant" }),
  }

  for _, err in ipairs(scanErrors) do
    table.insert(body, ui.label({ text = err, fontSize = 11, color = "error", maxLines = 2 }))
  end
  if actionStatus ~= "" then
    table.insert(body, ui.label({ text = actionStatus, fontSize = 11, color = "on_surface_variant", maxLines = 2 }))
  end

  local content = {}
  local presentAppIds = {}
  if showAddApps then
    for _, item in ipairs(items) do
      if item.category == "apps" then presentAppIds[item.id] = true end
    end
  end
  if scanning and #items == 0 then
    table.insert(content, ui.label({ text = "Reading startup sources…", color = "on_surface_variant" }))
  elseif showAddApps then
    table.insert(content, ui.row({ align = "center", justify = "space_between" }, {
      ui.label({ text = "Add an installed application", fontWeight = "bold", color = "on_surface" }),
      ui.row({ gap = 6, align = "center" }, {
        ui.button({ text = "Refresh apps", variant = "outline", controlSize = "sm", onClick = function() startAppScan(true); render() end }),
        ui.button({ text = "Back to startup list", variant = "ghost", controlSize = "sm", onClick = function() showAddApps = false; render() end }),
      }),
    }))
    table.insert(content, ui.input({ key = "startup-app-search", value = appQuery, placeholder = "Search installed applications", controlSize = "md", onChange = function(value) appQuery = value or ""; render() end }))
    if appScanLoading then
      table.insert(content, ui.label({ text = "Finding installed applications…", fontSize = 12, color = "on_surface_variant" }))
    else
      local choices = {}
      for _, app in ipairs(availableApps) do
        if contains(app.name, appQuery) or contains(app.id, appQuery) then table.insert(choices, app) end
      end
      if #choices == 0 then
        table.insert(content, ui.label({ text = "No matching installed applications.", fontSize = 12, color = "on_surface_variant" }))
      else
        for _, app in ipairs(choices) do
          local alreadyPresent = presentAppIds["autostart:" .. app.id] == true
          table.insert(content, ui.row({ key = "add-app-" .. app.id, align = "center", gap = 10, padding = 8, fill = "surface_container", radius = 8 }, {
            ui.column({ gap = 2, flexGrow = 1 }, {
              ui.label({ text = app.name, fontWeight = "medium", color = "on_surface", maxLines = 1 }),
              ui.label({ text = app.id, fontSize = 10, color = "on_surface_variant", maxLines = 1 }),
            }),
            ui.button({ text = alreadyPresent and "Already starts" or "Add", variant = alreadyPresent and "ghost" or "primary", controlSize = "sm", enabled = not alreadyPresent, onClick = function() addApplication(app) end }),
          }))
        end
      end
    end
  elseif #visible == 0 then
    table.insert(content, ui.column({ gap = 6, padding = 18, fill = "surface_container", radius = 10 }, {
      ui.label({ text = query == "" and "No startup items found" or "No matching items", fontWeight = "bold", color = "on_surface" }),
      ui.label({ text = query == "" and "Refresh to scan this source again." or "Try a different search term.", fontSize = 12, color = "on_surface_variant" }),
    }))
  elseif selectedCategory == "apps" then
    local scopes = {
      { id = "user", label = "User entries" },
      { id = "system", label = "System entries" },
    }
    local visibleByScope = { user = {}, system = {} }
    for _, item in ipairs(visible) do
      local scopeItems = visibleByScope[item.scope]
      if scopeItems then table.insert(scopeItems, item) end
    end
    for _, scope in ipairs(scopes) do
      local scopedItems = visibleByScope[scope.id]
      if #scopedItems > 0 then
        local isCollapsed = collapsedAppScopes[scope.id] == true
        table.insert(content, ui.button({
          text = (isCollapsed and "▸ " or "▾ ") .. scope.label .. " · " .. tostring(#scopedItems),
          variant = "outline",
          controlSize = "sm",
          onClick = function()
            collapsedAppScopes[scope.id] = not isCollapsed
            render()
          end,
        }))
        if not isCollapsed then
          for _, item in ipairs(scopedItems) do table.insert(content, itemCard(item)) end
        end
      end
    end
  else
    for _, item in ipairs(visible) do table.insert(content, itemCard(item)) end
  end

  table.insert(body, ui.scroll({ flexGrow = 1, minHeight = 0, gap = 10, align = "stretch" }, content))
  panel.render(ui.column({
    key = "startup-manager-panel",
    flexGrow = 1,
    gap = 12,
    padding = 14,
    align = "stretch",
    fill = "surface",
    radius = 14,
    border = "outline_variant",
    borderWidth = 1,
  }, body))
end

function onOpen(context)
  if context == "add-apps" then
    selectedCategory = "apps"
    showAddApps = true
    startAppScan()
  else
    showAddApps = false
    for _, category in ipairs(categories) do
      if category.id == context then selectedCategory = context; break end
    end
  end
  render()
  if not scanned then refreshInventory() end
end

function onSearch(value)
  query = value or ""
  render()
end
