-- Host stubs for tests/panel_test.sh: an in-memory filesystem, a fake systemctl
-- and a ui.* tree recorder. panel_test.sh concatenates this file, desktop.luau,
-- panel.luau and panel_cases.luau into one chunk, so the panel sees these globals.

local files = {}
local reads = { inFlight = 0, peak = 0, queue = {} }
local commands = {}
local userUnits = { ["demo.service"] = "disabled", ["kept.service"] = "enabled" }
local tree = nil

local function dirOf(path) return string.match(path, "^(.*)/[^/]+$") end

local function runQueue()
  while #reads.queue > 0 do
    local job = table.remove(reads.queue, 1)
    job()
  end
end

noctalia = {
  tr = function(key, subst)
    local text = key
    for name, value in pairs(subst or {}) do text ..= " " .. name .. "=" .. tostring(value) end
    return text
  end,
  getenv = function(name)
    if name == "HOME" then return "/srv/test-home" end
    if name == "XDG_CURRENT_DESKTOP" then return "Hyprland" end
    return nil
  end,
  getSetting = function() return nil end,
  appIconPath = function() return nil end,
  fileExists = function(path) return files[path] ~= nil end,
  commandExists = function(name) return name ~= "missing" end,
  readFile = function(path)
    if files[path] == nil then return nil, "not found" end
    return files[path], nil
  end,
  readFileAsync = function(path, callback)
    if reads.inFlight >= 4 or H.refuseReads then return false end
    reads.inFlight += 1
    reads.peak = math.max(reads.peak, reads.inFlight)
    table.insert(reads.queue, function()
      reads.inFlight -= 1
      callback(files[path])
    end)
    return true
  end,
  writeFile = function(path, contents)
    files[path] = contents
    return true, nil
  end,
  mkdirAll = function() return true, nil end,
  removeFile = function(path)
    if files[path] == nil then return false, "not found" end
    files[path] = nil
    return true, nil
  end,
  listDir = function(dir)
    local names = {}
    for path in pairs(files) do
      if dirOf(path) == dir then table.insert(names, string.match(path, "[^/]+$")) end
    end
    table.sort(names)
    if #names == 0 then return nil, "missing" end
    return names, nil
  end,
  runAsync = function(argv, callback)
    table.insert(commands, table.concat(argv, " "))
    local stdout = ""
    local verb = argv[2] == "--user" and argv[3] or argv[2]
    if argv[2] == "--user" and (verb == "enable" or verb == "disable") then
      userUnits[argv[4]] = if verb == "enable" then "enabled" else "disabled"
    elseif verb == "list-unit-files" and argv[2] == "--user" then
      for unit, state in pairs(userUnits) do stdout ..= unit .. " " .. state .. " -\n" end
    elseif verb == "list-unit-files" then
      stdout = "sshd.service enabled disabled\n"
    elseif verb == "show" and argv[2] == "--user" then
      stdout = "Id=app-user\\x2dapp@autostart.service\nActiveState=active\nMemoryCurrent=209715200\nDescription=User App\n\n"
        .. "Id=xdg-desktop-autostart.target\nActiveState=active\nMemoryCurrent=[not set]\nDescription=t\n\n"
        .. "Id=kept.service\nActiveState=active\nMemoryCurrent=524288\nDescription=Kept Service\n"
    elseif verb == "show" then
      stdout = "Id=sshd.service\nActiveState=active\nMemoryCurrent=4194304\nDescription=OpenSSH Daemon\n"
    end
    table.insert(reads.queue, function() callback({ exitCode = 0, stdout = stdout, stderr = "" }) end)
    return true
  end,
  openPath = function() end,
  revealPath = function() end,
}

local function node(kind)
  return function(props, children) return { kind = kind, props = props or {}, children = children or {} } end
end
ui = {}
for _, kind in ipairs({ "column", "row", "scroll", "box", "label", "glyph", "image", "separator", "spacer", "button", "input", "toggle" }) do
  ui[kind] = node(kind)
end
panel = {
  render = function(root) tree = root end,
  close = function() end,
}

-- Test helpers shared with panel_cases.luau.
H = {
  files = files,
  reads = reads,
  commands = commands,
  userUnits = userUnits,
  flush = runQueue,
  tree = function() return tree end,
}

function H.find(predicate, root)
  root = root or tree
  if root == nil then return nil end
  if predicate(root) then return root end
  for _, child in ipairs(root.children) do
    local found = H.find(predicate, child)
    if found then return found end
  end
  return nil
end

function H.byKey(key) return H.find(function(n) return n.props.key == key end) end
function H.button(prefix)
  return H.find(function(n) return n.kind == "button" and n.props.text ~= nil and string.sub(n.props.text, 1, #prefix) == prefix end)
end
function H.buttonIn(key, prefix)
  return H.find(function(n) return n.kind == "button" and n.props.text ~= nil and string.sub(n.props.text, 1, #prefix) == prefix end, H.byKey(key))
end
function H.labelContaining(text)
  return H.find(function(n) return n.kind == "label" and n.props.text ~= nil and string.find(n.props.text, text, 1, true) ~= nil end)
end
function H.click(n)
  assert(n, "node not found")
  n.props.onClick()
  H.flush()
end
