-- Startup Manager panel: XDG Autostart apps (user entries and user overrides of
-- system entries), user systemd services, and view-only Hyprland commands and
-- system services. Desktop-entry rules live in desktop.luau.

local D = require("./desktop.luau")

local TABS = { "apps", "user_services", "hyprland", "system_services" }
local ENABLED_STATES = { enabled = true, ["enabled-runtime"] = true, linked = true, ["linked-runtime"] = true }
local TOGGLE_STATES = { enabled = true, ["enabled-runtime"] = true, disabled = true, linked = true, ["linked-runtime"] = true }

local tab = "apps"
local query = ""
local enabledFirst = false
local expanded = {}
local collapsed = { user = false, system = true }
local items = {}
local errors = {}
local status = nil -- { text, error }
local scanning = false
local lastScanned = ""
local generation = 0
local autostartActive = true
local busy = {}
local confirmRemove = nil
local optionDrafts = {}
local editingOptions = {}
local adding = false
local appQuery = ""
local apps = {}
local appsLoading = false
local appsLoaded = false
local appGeneration = 0
local radiusScale = 1
local closeButton = true

local render

local function tr(key, subst)
  return noctalia.tr(key, subst)
end

local function setStatus(text, isError)
  status = { text = text, error = isError == true }
end

local function home()
  return noctalia.getenv("HOME") or "~"
end

local function configHome()
  return noctalia.getenv("XDG_CONFIG_HOME") or (home() .. "/.config")
end

local function userAutostartDir()
  return configHome() .. "/autostart"
end

local function splitPath(value, fallback)
  local list = {}
  for part in string.gmatch((value or fallback) .. ":", "(.-):") do
    if part ~= "" then table.insert(list, part) end
  end
  return list
end

local function launchEnv()
  local desktops = {}
  for name in string.gmatch(noctalia.getenv("XDG_CURRENT_DESKTOP") or "", "[^:]+") do table.insert(desktops, name) end
  return {
    desktops = desktops,
    exists = function(program)
      if string.sub(program, 1, 1) == "/" then return noctalia.fileExists(program) end
      return noctalia.commandExists(program)
    end,
  }
end

-- Reads files with at most 4 requests in flight, the host's limit.
-- onEach(index, contents?) runs per file, onDone once; isCurrent() drops stale scans.
local function readFiles(paths, onEach, onDone, isCurrent)
  local nextIndex, inFlight, finished = 1, 0, false
  local pump
  local function complete(index, contents)
    inFlight -= 1
    if not isCurrent() then return end
    onEach(index, contents)
    pump()
  end
  pump = function()
    while inFlight < 4 and nextIndex <= #paths do
      local index = nextIndex
      nextIndex += 1
      inFlight += 1
      if not noctalia.readFileAsync(paths[index], function(contents) complete(index, contents) end) then
        -- Refused (the host's limit may be shared): read this small file directly.
        complete(index, (noctalia.readFile(paths[index])))
      end
    end
    if inFlight == 0 and nextIndex > #paths and not finished then
      finished = true
      onDone()
    end
  end
  pump()
end

-- ── Inventory ────────────────────────────────────────────────────────────────

-- Autostart files by name; a user file overrides a system file of the same name.
local function listAutostart()
  local files, order = {}, {}
  local function note(dir, owner)
    for _, name in ipairs(noctalia.listDir(dir) or {}) do
      if string.sub(name, -8) == ".desktop" then
        if files[name] == nil then
          files[name] = { name = name }
          table.insert(order, files[name])
        end
        files[name][owner] = files[name][owner] or (dir .. "/" .. name)
      end
    end
  end
  note(userAutostartDir(), "user")
  for _, dir in ipairs(splitPath(noctalia.getenv("XDG_CONFIG_DIRS"), "/etc/xdg")) do note(dir .. "/autostart", "system") end
  return order
end

local function appItem(entry, contents, env)
  local fields = D.parse(contents)
  local reason = D.blockReason(fields, env)
  return {
    id = "app:" .. entry.name,
    tab = "apps",
    name = fields.Name or entry.name,
    filename = entry.name,
    path = entry.user or entry.system,
    userPath = userAutostartDir() .. "/" .. entry.name,
    systemPath = entry.system,
    owner = if entry.user == nil then "system" elseif entry.system ~= nil then "override" else "user",
    fields = fields,
    command = fields.Exec,
    description = fields.Comment,
    icon = fields.Icon,
    reason = reason,
    enabled = reason == nil,
    toggleable = reason == nil or reason == "hidden",
    unit = D.unitName(entry.name),
  }
end

local function readHyprland()
  local path = configHome() .. "/hypr/config/autostart.lua"
  local contents = noctalia.readFile(path)
  local result = {}
  if type(contents) ~= "string" then return result end
  local lineNumber = 0
  for line in string.gmatch(contents .. "\n", "(.-)\r?\n") do
    lineNumber += 1
    local code = string.match(line, "^%s*(.-)%s*$") or ""
    if string.sub(code, 1, 2) ~= "--" then
      local command = string.match(code, '^hl%.exec_cmd%(%s*"(.*)"%s*%)') or string.match(code, "^hl%.exec_cmd%(%s*'(.*)'%s*%)")
      if command ~= nil then
        command = string.gsub(command, "\\([\"'\\])", "%1") -- show the command as Lua passes it
        table.insert(result, {
          id = "hypr:" .. lineNumber,
          tab = "hyprland",
          name = command,
          command = command,
          path = path,
          line = lineNumber,
          enabled = true,
        })
      end
    end
  end
  return result
end

local function parseUnitFiles(output)
  local states = {}
  for line in string.gmatch(output or "", "[^\n]+") do
    local unit, state = string.match(line, "^(%S+)%s+(%S+)")
    if unit ~= nil then states[unit] = state end
  end
  return states
end

-- `systemctl show` blocks: Id, ActiveState, MemoryCurrent, Description.
local function parseShow(output)
  local units = {}
  for block in string.gmatch((output or "") .. "\n\n", "(.-)\n\n") do
    local props = {}
    for key, value in string.gmatch(block, "(%w+)=([^\n]*)") do props[key] = value end
    if props.Id ~= nil then
      local memory = tonumber(props.MemoryCurrent)
      units[props.Id] = {
        active = props.ActiveState == "active" or props.ActiveState == "activating" or props.ActiveState == "reloading",
        memory = if memory ~= nil and memory < 2 ^ 60 then memory else nil,
        description = props.Description,
      }
    end
  end
  return units
end

local function serviceItems(scope, unitFiles, runtime)
  local localUnits = {}
  if scope == "user" then
    for _, name in ipairs(noctalia.listDir(configHome() .. "/systemd/user") or {}) do
      if string.sub(name, -8) == ".service" then localUnits[name] = true end
    end
  end
  local names = {}
  for unit, state in pairs(unitFiles) do
    local isService = string.sub(unit, -8) == ".service" and string.sub(unit, -9) ~= "@.service"
    if isService and string.sub(unit, 1, 4) ~= "app-" and (ENABLED_STATES[state] or localUnits[unit]) then
      table.insert(names, unit)
    end
  end
  local result = {}
  for _, unit in ipairs(names) do
    local state = unitFiles[unit]
    local live = runtime[unit] or {}
    table.insert(result, {
      id = scope .. ":" .. unit,
      tab = scope == "user" and "user_services" or "system_services",
      name = live.description and live.description ~= "" and live.description or string.gsub(unit, "%.service$", ""),
      unit = unit,
      scope = scope,
      state = state,
      enabled = ENABLED_STATES[state] == true,
      toggleable = scope == "user" and TOGGLE_STATES[state] == true,
      reason = if state == "static" then "static" else nil,
    })
  end
  return result
end

-- Reads every source asynchronously, then swaps in the new list in one step,
-- so each host callback stays small and the old list stays visible meanwhile.
local function refresh()
  generation += 1
  local current = generation
  scanning = true
  render()

  local env = launchEnv()
  local entries = listAutostart()
  local appItems = {}
  local results = {}
  local pending = 5 -- four systemctl queries and the autostart files

  local function finish()
    local nextItems, nextErrors = {}, {}
    for _, entry in ipairs(entries) do
      if appItems[entry.name] then table.insert(nextItems, appItems[entry.name]) end
    end
    for _, item in ipairs(readHyprland()) do table.insert(nextItems, item) end
    local runtime = {}
    for _, scope in ipairs({ "user", "system" }) do
      local files, show = results[scope .. "-files"], results[scope .. "-show"]
      if show == nil or show.exitCode ~= 0 or files == nil or files.exitCode ~= 0 then
        table.insert(nextErrors, tr("status.query_failed", { what = scope .. " services" }))
      end
      runtime[scope] = parseShow(show and show.exitCode == 0 and show.stdout or "")
      if files and files.exitCode == 0 then
        for _, item in ipairs(serviceItems(scope, parseUnitFiles(files.stdout), runtime[scope])) do table.insert(nextItems, item) end
      end
    end
    local target = runtime.user["xdg-desktop-autostart.target"]
    autostartActive = target == nil or target.active
    for _, item in ipairs(nextItems) do
      if item.unit then
        local live = runtime[item.scope or "user"][item.unit]
        item.running = live ~= nil and live.active
        item.memory = if live and live.active then live.memory else nil
      end
    end
    items, errors = nextItems, nextErrors
    scanning = false
    lastScanned = os.date("%H:%M")
    render()
  end
  local function received()
    if current ~= generation then return false end
    pending -= 1
    if pending == 0 then finish() end
    return true
  end

  local paths = {}
  for index, entry in ipairs(entries) do paths[index] = entry.user or entry.system end
  readFiles(paths, function(index, contents)
    if type(contents) == "string" then appItems[entries[index].name] = appItem(entries[index], contents, env) end
  end, received, function() return current == generation end)

  -- System unit files are filtered to enabled states: the full list is ~700 lines.
  local queries = {
    ["user-files"] = { "systemctl", "--user", "list-unit-files", "--type=service", "--no-legend", "--no-pager", "--plain" },
    ["system-files"] = { "systemctl", "list-unit-files", "--type=service", "--state=enabled,enabled-runtime,linked,linked-runtime", "--no-legend", "--no-pager", "--plain" },
    ["user-show"] = { "systemctl", "--user", "show", "*.service", "xdg-desktop-autostart.target", "-p", "Id,ActiveState,MemoryCurrent,Description", "--no-pager" },
    ["system-show"] = { "systemctl", "show", "*.service", "-p", "Id,ActiveState,MemoryCurrent,Description", "--no-pager" },
  }
  for key, cmd in pairs(queries) do
    local accepted = noctalia.runAsync(cmd, function(result)
      results[key] = result
      received()
    end, 10000)
    if not accepted then
      results[key] = { exitCode = 1, stdout = "", stderr = "" }
      received()
    end
  end
end

-- ── Actions ──────────────────────────────────────────────────────────────────

local function writeEntry(path, contents)
  local okDir, dirError = noctalia.mkdirAll(string.match(path, "^(.*)/[^/]+$"))
  if not okDir then
    setStatus(tr("status.write_failed", { path = path, error = tostring(dirError) }), true)
    return false
  end
  local ok, err = noctalia.writeFile(path, contents)
  if not ok then setStatus(tr("status.write_failed", { path = path, error = tostring(err) }), true) end
  return ok
end

local function readEntry(path)
  local contents, err = noctalia.readFile(path)
  if type(contents) ~= "string" then
    setStatus(tr("status.read_failed", { path = path, error = tostring(err) }), true)
    render()
    return nil
  end
  return contents
end

-- Edits the user's copy of an entry; a system entry gets a user override.
local function editApp(item, changes, message)
  local contents = readEntry(item.path)
  if contents == nil then return end
  if writeEntry(item.userPath, D.edit(contents, changes)) then setStatus(message) end
  refresh()
end

local function setAppEnabled(item, enabled)
  editApp(item, D.enableChanges(enabled), tr(enabled and "status.enabled" or "status.disabled", { name = item.name }))
end

local function removeApp(item)
  confirmRemove = nil
  local ok, err = noctalia.removeFile(item.userPath)
  if ok then
    setStatus(tr(item.owner == "override" and "status.reset" or "status.removed", { name = item.name }))
  else
    setStatus(tr("status.remove_failed", { path = item.userPath, error = tostring(err) }), true)
  end
  refresh()
end

local function saveOptions(item)
  local changes, err = D.launchOptionChanges(item.fields, optionDrafts[item.id] or "")
  if changes == nil then
    setStatus(tr("status." .. err), true)
    render()
    return
  end
  editingOptions[item.id] = nil
  optionDrafts[item.id] = nil
  editApp(item, changes, tr("status.options_saved", { name = item.name }))
end

local function systemctlUser(item, verb)
  busy[item.id] = true
  render()
  local accepted = noctalia.runAsync({ "systemctl", "--user", verb, item.unit }, function(result)
    busy[item.id] = nil
    if result.exitCode == 0 then
      setStatus(tr("status.service_" .. verb, { unit = item.unit }))
    else
      local detail = string.match(result.stderr or "", "^%s*(.-)%s*$")
      setStatus(tr("status.command_failed", { command = "systemctl --user " .. verb, error = detail ~= "" and detail or tostring(result.exitCode) }), true)
    end
    refresh()
  end, 15000)
  if not accepted then
    busy[item.id] = nil
    setStatus(tr("status.command_failed", { command = "systemctl", error = "not started" }), true)
    render()
  end
end

local function toggle(item, enabled)
  if busy[item.id] or not item.toggleable then return end
  if item.tab == "apps" then
    setAppEnabled(item, enabled)
  else
    systemctlUser(item, enabled and "enable" or "disable")
  end
end

local function loadApps(force)
  if appsLoading or (appsLoaded and not force) then return end
  appGeneration += 1
  local current = appGeneration
  apps = {}
  appsLoading = true
  local paths, seen = {}, {}
  local dataHome = noctalia.getenv("XDG_DATA_HOME") or (home() .. "/.local/share")
  local dirs = { dataHome }
  for _, dir in ipairs(splitPath(noctalia.getenv("XDG_DATA_DIRS"), "/usr/local/share:/usr/share")) do table.insert(dirs, dir) end
  for _, dir in ipairs(dirs) do
    for _, name in ipairs(noctalia.listDir(dir .. "/applications") or {}) do
      if string.sub(name, -8) == ".desktop" and not seen[name] then
        seen[name] = true
        table.insert(paths, dir .. "/applications/" .. name)
      end
    end
  end
  readFiles(paths, function(index, contents)
    local fields = D.parse(contents)
    if fields.Type == "Application" and fields.Name and not D.isTrue(fields.Hidden) and not D.isTrue(fields.NoDisplay) then
      table.insert(apps, { id = string.match(paths[index], "[^/]+$"), name = fields.Name, path = paths[index], icon = fields.Icon })
    end
  end, function()
    table.sort(apps, function(a, b) return string.lower(a.name) < string.lower(b.name) end)
    appsLoading = false
    appsLoaded = true
    render()
  end, function() return current == appGeneration end)
end

local function addApp(app)
  local contents = readEntry(app.path)
  if contents == nil then return end
  local fields = D.parse(contents)
  local name = fields.Name or app.name
  if writeEntry(userAutostartDir() .. "/" .. app.id, D.edit(contents, D.enableChanges(true))) then
    adding = false
    appQuery = ""
    setStatus(tr("status.added", { name = name }))
  end
  refresh()
end

-- ── View ─────────────────────────────────────────────────────────────────────

local function matches(item)
  if query == "" then return true end
  local needle = string.lower(query)
  for _, value in ipairs({ item.name, item.command, item.unit, item.filename, item.description }) do
    if value and string.find(string.lower(value), needle, 1, true) then return true end
  end
  return false
end

local function iconNode(name, fallback)
  local path = name and name ~= "" and noctalia.appIconPath(name, 32) or nil
  if path then return ui.image({ path = path, width = 22, height = 22, fit = "contain" }) end
  return ui.glyph({ name = fallback, size = 20, color = "on_surface_variant" })
end

local function subtitle(item)
  if item.reason ~= nil and item.reason ~= "hidden" then
    local desktops = item.fields and item.fields.OnlyShowIn and string.gsub(item.fields.OnlyShowIn, ";$", ""):gsub(";", ", ") or ""
    return tr("reason." .. item.reason, { desktops = desktops }), "error"
  end
  if item.tab == "apps" then return tr("source." .. item.owner), "on_surface_variant" end
  if item.tab == "hyprland" then return tr("source.hyprland", { line = item.line }), "on_surface_variant" end
  return tr(item.scope == "user" and "source.user_service" or "source.system_service", { state = item.state }), "on_surface_variant"
end

local function runningLabel(item)
  if item.running == nil then return nil end
  -- Under 1 MiB means the app's processes live elsewhere (Flatpak moves them to
  -- their own scope), so the unit's figure would mislead.
  local memory = if item.memory and item.memory >= 1048576 then D.formatBytes(item.memory) else nil
  local text = item.running and ("● " .. tr("running") .. (memory and (" · " .. memory) or "")) or ("○ " .. tr("not_running"))
  return ui.label({ text = text, fontSize = 11, color = item.running and "primary" or "on_surface_variant" })
end

local function smallButton(text, glyph, variant, onClick, enabled)
  return ui.button({ text = text, glyph = glyph, variant = variant or "outline", controlSize = "sm", enabled = enabled ~= false, onClick = onClick })
end

local function detailLine(label, value)
  return ui.column({ gap = 2 }, {
    ui.label({ text = label, fontSize = 11, fontWeight = "semibold", color = "on_surface_variant" }),
    ui.label({ text = value, fontSize = 12, color = "on_surface", maxLines = 3 }),
  })
end

local function optionsSection(item)
  local parts = D.splitExec(item.command)
  if parts == nil then
    return { ui.label({ text = tr("detail.complex_exec"), fontSize = 11, color = "on_surface_variant", maxLines = 2 }) }
  end
  if not editingOptions[item.id] then
    local row = {
      ui.column({ gap = 2, flexGrow = 1 }, {
        ui.label({ text = tr("detail.options"), fontSize = 11, fontWeight = "semibold", color = "on_surface_variant" }),
        ui.label({ text = parts.options ~= "" and parts.options or tr("detail.options_none"), fontSize = 12, color = "on_surface" }),
      }),
      smallButton(tr("actions.edit_options"), "pencil", "outline", function()
        optionDrafts[item.id] = parts.options
        editingOptions[item.id] = true
        render()
      end),
    }
    local restore = D.restoreChanges(item.fields)
    if restore ~= nil and restore.Exec ~= item.command then
      table.insert(row, smallButton(tr("actions.restore_command"), "arrow-back-up", "ghost", function()
        editApp(item, restore, tr("status.restored", { name = item.name }))
      end))
    end
    return { ui.row({ align = "center", gap = 8 }, row) }
  end
  return {
    ui.row({ align = "center", gap = 8 }, {
      ui.input({
        key = "options-" .. item.id,
        flexGrow = 1,
        value = optionDrafts[item.id] or "",
        placeholder = "-silent",
        controlSize = "sm",
        focus = true,
        onChange = function(value) optionDrafts[item.id] = value or "" end,
        onSubmit = function() saveOptions(item) end,
      }),
      smallButton(tr("actions.cancel"), "x", "ghost", function()
        editingOptions[item.id] = nil
        optionDrafts[item.id] = nil
        render()
      end),
      smallButton(tr("actions.save_options"), "check", "primary", function() saveOptions(item) end),
    }),
    ui.label({ text = tr("detail.options_hint"), fontSize = 10, color = "on_surface_variant", maxLines = 2 }),
  }
end

local function details(item)
  local nodes = {}
  if item.path then
    table.insert(nodes, detailLine(tr("detail.file"), item.path .. (item.line and (":" .. item.line) or "")))
  end
  if item.unit and item.tab ~= "hyprland" then table.insert(nodes, detailLine(tr("detail.unit"), item.unit)) end
  if item.command and item.tab ~= "hyprland" then table.insert(nodes, detailLine(tr("detail.command"), item.command)) end
  if item.description and item.description ~= "" then
    table.insert(nodes, ui.label({ text = item.description, fontSize = 12, color = "on_surface_variant", maxLines = 3 }))
  end
  if item.tab == "apps" and item.owner ~= "system" then
    for _, node in ipairs(optionsSection(item)) do table.insert(nodes, node) end
  end

  local actions = {}
  if item.path then
    table.insert(actions, smallButton(tr("actions.open_file"), "file-text", "outline", function() noctalia.openPath(item.path) end))
    table.insert(actions, smallButton(tr("actions.reveal"), "folder-open", "outline", function() noctalia.revealPath(item.path) end))
  end
  if item.tab == "user_services" then
    local isBusy = busy[item.id] == true
    if item.running then
      table.insert(actions, smallButton(tr("actions.restart"), "refresh", "outline", function() systemctlUser(item, "restart") end, not isBusy))
      table.insert(actions, smallButton(tr("actions.stop"), "player-stop", "outline", function() systemctlUser(item, "stop") end, not isBusy))
    else
      table.insert(actions, smallButton(tr("actions.start"), "player-play", "outline", function() systemctlUser(item, "start") end, not isBusy))
    end
  end
  if item.tab == "apps" and item.owner ~= "system" then
    if confirmRemove == item.id then
      table.insert(actions, ui.label({ text = tr("actions.confirm_remove"), fontSize = 12, color = "error" }))
      table.insert(actions, smallButton(tr("actions.confirm"), "trash", "destructive", function() removeApp(item) end))
      table.insert(actions, smallButton(tr("actions.cancel"), "x", "ghost", function() confirmRemove = nil; render() end))
    elseif item.owner == "override" then
      table.insert(actions, smallButton(tr("actions.reset"), "arrow-back-up", "ghost", function() removeApp(item) end))
    else
      table.insert(actions, smallButton(tr("actions.remove"), "trash", "ghost", function() confirmRemove = item.id; render() end))
    end
  end
  if #actions > 0 then table.insert(nodes, ui.row({ gap = 6, align = "center" }, actions)) end
  if item.tab == "apps" then
    table.insert(nodes, ui.label({ text = tr("detail.next_login"), fontSize = 10, color = "on_surface_variant", maxLines = 2 }))
  end
  return nodes
end

local function itemRow(item)
  local open = expanded[item.id] == true
  local text, color = subtitle(item)
  local control
  if item.toggleable then
    control = ui.toggle({
      key = "toggle-" .. item.id,
      checked = item.enabled,
      enabled = not busy[item.id],
      onChange = function(value) toggle(item, value == "true") end,
    })
  else
    control = ui.glyph({ name = "lock", size = 16, color = "on_surface_variant" })
  end
  local header = ui.row({ align = "center", gap = 12 }, {
    iconNode(item.icon, item.tab == "hyprland" and "terminal-2" or (item.tab == "apps" and "app-window" or "settings")),
    ui.column({ gap = 2, flexGrow = 1 }, {
      ui.label({ text = item.name, fontWeight = "medium", color = "on_surface", maxLines = 1 }),
      ui.label({ text = text, fontSize = 11, color = color, maxLines = 1 }),
    }),
    runningLabel(item) or ui.spacer({ width = 0 }),
    control,
    ui.button({
      glyph = open and "chevron-up" or "chevron-down",
      variant = "ghost",
      controlSize = "sm",
      tooltip = tr("actions.details"),
      onClick = function()
        expanded[item.id] = not open
        render()
      end,
    }),
  })
  local children = { header }
  if open then
    table.insert(children, ui.separator({ orientation = "horizontal" }))
    for _, node in ipairs(details(item)) do table.insert(children, node) end
  end
  return ui.column({
    key = "item-" .. item.id,
    gap = 8,
    padding = 8,
    paddingH = 12,
    fill = "surface_container",
    radius = 8 * radiusScale,
  }, children)
end

local function addView()
  local nodes = {
    ui.row({ align = "center", gap = 8 }, {
      ui.button({ glyph = "chevron-left", variant = "ghost", controlSize = "sm", tooltip = tr("actions.back"), onClick = function() adding = false; render() end }),
      ui.label({ text = tr("add_title"), fontWeight = "bold", color = "on_surface", flexGrow = 1 }),
      ui.button({ glyph = "refresh", variant = "ghost", controlSize = "sm", tooltip = tr("actions.refresh"), onClick = function() loadApps(true); render() end }),
    }),
    ui.input({ key = "app-search", value = appQuery, placeholder = tr("search_apps"), focus = true, onChange = function(value) appQuery = value or ""; render() end }),
  }
  local rows = {}
  if appsLoading then
    table.insert(rows, ui.label({ text = tr("finding_apps"), color = "on_surface_variant" }))
  else
    local present = {}
    for _, item in ipairs(items) do
      if item.tab == "apps" and item.owner ~= "system" then present[item.filename] = true end
    end
    local needle = string.lower(appQuery)
    for _, app in ipairs(apps) do
      if needle == "" or string.find(string.lower(app.name .. " " .. app.id), needle, 1, true) then
        local added = present[app.id] == true
        table.insert(rows, ui.row({ key = "add-" .. app.id, align = "center", gap = 12, padding = 8, paddingH = 12, fill = "surface_container", radius = 8 * radiusScale }, {
          iconNode(app.icon, "app-window"),
          ui.column({ gap = 2, flexGrow = 1 }, {
            ui.label({ text = app.name, fontWeight = "medium", color = "on_surface", maxLines = 1 }),
            ui.label({ text = app.id, fontSize = 10, color = "on_surface_variant", maxLines = 1 }),
          }),
          smallButton(added and tr("already_added") or tr("actions.add_one"), added and "check" or "plus", added and "ghost" or "primary", function() addApp(app) end, not added),
        }))
      end
    end
    if #rows == 0 then table.insert(rows, ui.label({ text = tr("no_match"), color = "on_surface_variant" })) end
  end
  table.insert(nodes, ui.scroll({ flexGrow = 1, gap = 6, align = "stretch" }, rows))
  return nodes
end

local function listView(visible)
  local rows = {}
  if scanning and #items == 0 then
    table.insert(rows, ui.label({ text = tr("scanning"), color = "on_surface_variant" }))
  elseif #visible == 0 then
    table.insert(rows, ui.label({ text = query == "" and tr("empty") or tr("no_match"), color = "on_surface_variant" }))
  elseif tab == "apps" then
    for _, group in ipairs({ "user", "system" }) do
      local members = {}
      for _, item in ipairs(visible) do
        -- Overrides stay with their system entry, so a row never moves when toggled.
        if (item.owner ~= "user") == (group == "system") then table.insert(members, item) end
      end
      if #members > 0 then
        local isCollapsed = collapsed[group] and query == ""
        table.insert(rows, ui.button({
          key = "group-" .. group,
          text = tr("groups." .. group) .. " · " .. #members,
          glyph = isCollapsed and "chevron-right" or "chevron-down",
          variant = "ghost",
          controlSize = "sm",
          contentAlign = "start",
          onClick = function() collapsed[group] = not collapsed[group]; render() end,
        }))
        if not isCollapsed then
          for _, item in ipairs(members) do table.insert(rows, itemRow(item)) end
        end
      end
    end
  else
    for _, item in ipairs(visible) do table.insert(rows, itemRow(item)) end
  end
  return ui.scroll({ flexGrow = 1, gap = 6, align = "stretch" }, rows)
end

render = function()
  local counts, visible = {}, {}
  local enabledCount, runningCount = 0, 0
  for _, item in ipairs(items) do
    counts[item.tab] = (counts[item.tab] or 0) + 1
    if item.tab == tab and matches(item) then
      table.insert(visible, item)
      if item.enabled then enabledCount += 1 end
      if item.running then runningCount += 1 end
    end
  end
  table.sort(visible, function(a, b)
    if enabledFirst and a.enabled ~= b.enabled then return a.enabled end
    return string.lower(a.name) < string.lower(b.name)
  end)

  local header = {
    ui.column({ gap = 2, flexGrow = 1 }, {
      ui.label({ text = tr("title"), fontSize = 16, fontWeight = "bold", color = "on_surface" }),
      ui.label({ text = tr("subtitle"), fontSize = 11, color = "on_surface_variant" }),
    }),
  }
  if tab == "apps" and not adding then
    table.insert(header, ui.button({ glyph = "plus", variant = "primary", tooltip = tr("actions.add"), onClick = function()
      adding = true
      status = nil
      loadApps(false)
      render()
    end }))
  end
  table.insert(header, ui.button({ glyph = enabledFirst and "toggle-right" or "sort-ascending-letters", variant = "ghost", tooltip = tr(enabledFirst and "actions.sort_enabled" or "actions.sort_name"), onClick = function()
    enabledFirst = not enabledFirst
    render()
  end }))
  table.insert(header, ui.button({ glyph = "refresh", variant = "ghost", tooltip = tr("actions.refresh"), enabled = not scanning, onClick = function() refresh() end }))
  if closeButton then
    table.insert(header, ui.button({ glyph = "close", variant = "ghost", tooltip = tr("actions.close"), onClick = function() panel.close() end }))
  end

  -- Button row rather than ui.segmented, which needs plugin_api 60 (Noctalia 5.6.0 accepts up to 56).
  local tabButtons = {}
  for _, id in ipairs(TABS) do
    table.insert(tabButtons, ui.button({
      key = "tab-" .. id,
      text = tr("tabs." .. id) .. "  " .. (counts[id] or 0),
      variant = id == tab and "primary" or "ghost",
      selected = id == tab,
      controlSize = "sm",
      flexGrow = 1,
      onClick = function()
        tab = id
        adding = false
        render()
      end,
    }))
  end

  local body = {
    ui.row({ align = "center", gap = 4 }, header),
    ui.row({ gap = 4, padding = 4, fill = "surface_container", radius = 8 * radiusScale }, tabButtons),
  }

  if adding and tab == "apps" then
    for _, node in ipairs(addView()) do table.insert(body, node) end
  else
    table.insert(body, ui.input({ key = "search", value = query, placeholder = tr("search"), onChange = function(value) query = value or ""; render() end }))
    local summary = tr("summary", { shown = #visible, enabled = enabledCount, running = runningCount })
    if lastScanned ~= "" then summary ..= " · " .. tr("refreshed", { time = lastScanned }) end
    table.insert(body, ui.row({ align = "center", gap = 8 }, {
      ui.label({ text = tr("descriptions." .. tab), fontSize = 11, color = "on_surface_variant", maxLines = 2, flexGrow = 1 }),
      ui.label({ text = summary, fontSize = 11, color = "on_surface_variant" }),
    }))
    if tab == "apps" and not autostartActive then
      table.insert(body, ui.label({ text = tr("status.autostart_inactive"), fontSize = 11, color = "error", maxLines = 2 }))
    end
  end
  for _, err in ipairs(errors) do table.insert(body, ui.label({ text = err, fontSize = 11, color = "error", maxLines = 2 })) end
  if status ~= nil then
    table.insert(body, ui.label({ text = status.text, fontSize = 11, color = status.error and "error" or "primary", maxLines = 2 }))
  end
  if not (adding and tab == "apps") then table.insert(body, listView(visible)) end

  panel.render(ui.column({ key = "startup-manager", flexGrow = 1, gap = 10, align = "stretch" }, body))
end

function onOpen(context)
  radiusScale = noctalia.getSetting("shell.corner_radius_scale") or 1
  closeButton = noctalia.getSetting("shell.show_close_buttons") ~= false
  status = nil
  confirmRemove = nil
  adding = context == "add-apps"
  if adding then
    tab = "apps"
    loadApps(false)
  elseif table.find(TABS, context) then
    tab = context
  end
  render()
  refresh()
end
