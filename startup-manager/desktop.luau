--!strict
-- Pure helpers for XDG desktop entries and the systemd autostart generator.
-- No host calls, so tests/desktop_test.luau can run it with the plain luau CLI.

local M = {}

local GROUP = "[Desktop Entry]"
local ORIGINAL_EXEC_KEY = "X-Noctalia-Startup-Manager-Original-Exec"
local LEGACY_ARGS_KEY = "X-Noctalia-Startup-Manager-Args"
M.ORIGINAL_EXEC_KEY = ORIGINAL_EXEC_KEY

local function isTrue(value: string?): boolean
  return string.lower(value or "") == "true"
end
M.isTrue = isTrue

-- Lines without terminators, plus the file's line ending (CRLF files stay CRLF).
local function splitLines(contents: string): ({ string }, string)
  local eol = if string.find(contents, "\r\n", 1, true) then "\r\n" else "\n"
  local lines = {}
  for line in string.gmatch(contents .. "\n", "(.-)\r?\n") do
    table.insert(lines, line)
  end
  if lines[#lines] == "" then table.remove(lines) end
  return lines, eol
end

-- Unlocalized keys of the [Desktop Entry] group.
function M.parse(contents: string?): { [string]: string }
  local fields = {}
  local inGroup = false
  for _, line in ipairs((splitLines(contents or ""))) do
    if string.sub(line, 1, 1) == "[" then
      if inGroup then break end
      inGroup = line == GROUP
    elseif inGroup then
      local key, value = string.match(line, "^([%w%-]+)%s*=%s*(.*)$")
      if key ~= nil then fields[key] = value end
    end
  end
  return fields
end

-- Returns contents with each key in `changes` set (value) or removed (false),
-- inside [Desktop Entry] only. New keys go after the group's last key line.
function M.edit(contents: string?, changes: { [string]: string | false }): string
  local lines, eol = splitLines(contents or "")
  local hadTrailingEol = contents ~= nil and contents ~= "" and string.sub(contents, -1) == "\n"
  local out = {}
  local pending = table.clone(changes)
  local inGroup, sawGroup, lastKeyIndex = false, false, 0

  local function flush()
    -- Insert keys not yet written, in a stable order, after the last key line.
    local keys = {}
    for key, value in pairs(pending) do
      if value ~= false then table.insert(keys, key) end
    end
    table.sort(keys)
    for offset, key in ipairs(keys) do
      table.insert(out, lastKeyIndex + offset, key .. "=" .. (pending[key] :: string))
    end
    table.clear(pending)
  end

  for _, line in ipairs(lines) do
    if string.sub(line, 1, 1) == "[" then
      if inGroup then flush() end
      inGroup = line == GROUP
      sawGroup = sawGroup or inGroup
      table.insert(out, line)
      if inGroup then lastKeyIndex = #out end
    else
      local key = if inGroup then string.match(line, "^([%w%-]+)%s*=") else nil
      if key ~= nil and pending[key] ~= nil then
        if pending[key] ~= false then
          table.insert(out, key .. "=" .. (pending[key] :: string))
          lastKeyIndex = #out
        end
        pending[key] = nil
      else
        table.insert(out, line)
        if key ~= nil then lastKeyIndex = #out end
      end
    end
  end
  if inGroup then flush() end
  if not sawGroup then
    table.insert(out, 1, GROUP)
    lastKeyIndex = 1
    flush()
  end
  local result = table.concat(out, eol)
  if hadTrailingEol or contents == nil or contents == "" then result ..= eol end
  return result
end

-- Fields an autostart entry needs to be enabled or disabled. Hidden is what
-- systemd-xdg-autostart-generator honours; X-GNOME-Autostart-enabled keeps
-- GNOME-style tools in step.
function M.enableChanges(enabled: boolean): { [string]: string | false }
  return {
    Hidden = if enabled then false else "true",
    ["X-GNOME-Autostart-enabled"] = if enabled then false else "false",
  }
end

local function listContains(list: string?, wanted: { string }): boolean
  for item in string.gmatch(list or "", "[^;]+") do
    for _, desktop in ipairs(wanted) do
      if string.lower(item) == string.lower(desktop) then return true end
    end
  end
  return false
end

-- Mirrors systemd-xdg-autostart-generator(8). Returns nil when the entry will
-- start, otherwise a reason id (a translation key suffix).
-- env.desktops: XDG_CURRENT_DESKTOP split on ':'; env.exists(program) -> boolean.
function M.blockReason(fields: { [string]: string }, env: { desktops: { string }, exists: (string) -> boolean }): string?
  if isTrue(fields.Hidden) then return "hidden" end
  if isTrue(fields["X-systemd-skip"]) then return "skipped" end
  if fields["X-GNOME-Autostart-Phase"] ~= nil then return "gnome_phase" end
  local tryExec = fields.TryExec
  if tryExec ~= nil and tryExec ~= "" and not env.exists(tryExec) then return "try_exec" end
  if (fields.Exec or "") == "" then return "no_exec" end
  if fields.OnlyShowIn ~= nil and not listContains(fields.OnlyShowIn, env.desktops) then return "only_show_in" end
  if fields.NotShowIn ~= nil and listContains(fields.NotShowIn, env.desktops) then return "not_show_in" end
  return nil
end

-- Unit name the generator creates for an autostart file, e.g.
-- "arch-update-tray.desktop" -> "app-arch\x2dupdate\x2dtray@autostart.service".
function M.unitName(filename: string): string
  local stem = string.gsub(filename, "%.desktop$", "")
  local escaped = string.gsub(stem, "[^%w:_%.]", function(char: string): string
    return string.format("\\x%02x", string.byte(char))
  end)
  if string.sub(escaped, 1, 1) == "." then escaped = "\\x2e" .. string.sub(escaped, 2) end
  return "app-" .. escaped .. "@autostart.service"
end

-- Splits a simple Exec value into program, options and trailing field codes.
-- Returns nil for commands that use quoting or escapes, which are edited by hand.
function M.splitExec(exec: string?): { program: string, options: string, codes: string }?
  if exec == nil or exec == "" or string.find(exec, "[\"'\\`$]") then return nil end
  local program, options, codes = nil, {}, {}
  for token in string.gmatch(exec, "%S+") do
    if program == nil then
      program = token
    elseif string.match(token, "^%%[fFuUick]$") then
      table.insert(codes, token)
    else
      table.insert(options, token)
    end
  end
  if program == nil then return nil end
  return { program = program, options = table.concat(options, " "), codes = table.concat(codes, " ") }
end

-- Builds an Exec value from a split command and new options. Options are plain
-- space-separated tokens; quoting and shell syntax are refused.
function M.composeExec(parts: { program: string, codes: string }, options: string?): (string?, string?)
  local tokens = { parts.program }
  for token in string.gmatch(options or "", "%S+") do
    if not string.match(token, "^[%w%._/:=+,@%-]+$") then return nil, "invalid_options" end
    table.insert(tokens, token)
  end
  if parts.codes ~= "" then table.insert(tokens, parts.codes) end
  return table.concat(tokens, " "), nil
end

-- Changes that apply new launch options while remembering the first command
-- the plugin replaced, so it can be restored.
function M.launchOptionChanges(fields: { [string]: string }, options: string?): ({ [string]: string | false }?, string?)
  local parts = M.splitExec(fields.Exec)
  if parts == nil then return nil, "complex_exec" end
  local exec, err = M.composeExec(parts, options)
  if exec == nil then return nil, err end
  return {
    Exec = exec,
    [ORIGINAL_EXEC_KEY] = fields[ORIGINAL_EXEC_KEY] or fields.Exec,
    [LEGACY_ARGS_KEY] = false,
  }, nil
end

function M.restoreChanges(fields: { [string]: string }): { [string]: string | false }?
  local original = fields[ORIGINAL_EXEC_KEY]
  if original == nil then return nil end
  return { Exec = original, [ORIGINAL_EXEC_KEY] = false, [LEGACY_ARGS_KEY] = false }
end

-- Human-readable bytes, e.g. 212791296 -> "203 MB".
function M.formatBytes(bytes: number?): string?
  if bytes == nil or bytes <= 0 then return nil end
  local units = { "B", "KB", "MB", "GB" }
  local index = 1
  while bytes >= 1024 and index < #units do
    bytes /= 1024
    index += 1
  end
  return string.format(if bytes < 10 and index > 1 then "%.1f %s" else "%.0f %s", bytes, units[index])
end

return M
