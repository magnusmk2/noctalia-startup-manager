-- Panel behaviour tests; run through tests/panel_test.sh.

local failures, count = 0, 0
local function check(name, actual, expected)
  count += 1
  if actual ~= expected then
    failures += 1
    print(("FAIL %s\n  expected: %s\n  actual:   %s"):format(name, tostring(expected), tostring(actual)))
  end
end

local USER = "/srv/test-home/.config/autostart/"
local SYSTEM = "/etc/xdg/autostart/"
local f = H.files
f[USER .. "user-app.desktop"] = "[Desktop Entry]\nType=Application\nName=User App\nExec=/usr/bin/userapp -silent %U\n"
f[USER .. "win.desktop"] = "[Desktop Entry]\r\nType=Application\r\nName=Win App\r\nExec=win\r\n"
f[SYSTEM .. "sys.desktop"] = "[Desktop Entry]\nType=Application\nName=Sys App\nExec=sys\n"
f[SYSTEM .. "kde.desktop"] = "[Desktop Entry]\nType=Application\nName=KDE Only\nExec=kde\nOnlyShowIn=KDE;\n"
f[SYSTEM .. "gone.desktop"] = "[Desktop Entry]\nType=Application\nName=Gone\nExec=gone\nTryExec=missing\n"
f["/srv/test-home/.config/hypr/config/autostart.lua"] = 'hl.on("hyprland.start", function ()\n  hl.exec_cmd("sh -c \'echo \\"hi\\"\'")\n  -- hl.exec_cmd("skipped")\nend)\n'
f["/srv/test-home/.config/systemd/user/demo.service"] = "[Service]\nExecStart=/bin/true\n"
for i = 1, 12 do
  f["/usr/share/applications/app" .. i .. ".desktop"] = "[Desktop Entry]\nType=Application\nName=Installed " .. i .. "\nExec=app" .. i .. "\n"
end
f["/usr/share/applications/hidden.desktop"] = "[Desktop Entry]\nType=Application\nName=Hidden\nExec=h\nNoDisplay=true\n"

local function expand(id)
  local row = H.byKey("item-" .. id)
  assert(row, "row " .. id)
  H.click(H.find(function(n) return n.kind == "button" and n.props.tooltip == "actions.details" end, row))
end

local function toggle(id, value)
  local control = H.byKey("toggle-" .. id)
  assert(control, "toggle " .. id)
  control.props.onChange(value)
  H.flush()
end

-- Open and scan
onOpen(nil)
H.flush()
check("user entry listed", H.byKey("item-app:user-app.desktop") ~= nil, true)
H.click(H.button("groups.system"))
check("system entry listed", H.byKey("item-app:sys.desktop") ~= nil, true)
check("blocked entry has no toggle", H.byKey("toggle-app:kde.desktop"), nil)
check("OnlyShowIn reason shown", H.labelContaining("reason.only_show_in desktops=KDE") ~= nil, true)
check("TryExec reason shown", H.labelContaining("reason.try_exec") ~= nil, true)
check("running memory shown", H.labelContaining("200 MB") ~= nil, true)
local summary = H.labelContaining("summary").props.text
check("summary shown", string.find(summary, "shown=5", 1, true) ~= nil, true)
check("summary enabled", string.find(summary, "enabled=3", 1, true) ~= nil, true)
check("summary running", string.find(summary, "running=1", 1, true) ~= nil, true)

H.click(H.button("tabs.hyprland"))
check("hyprland command unescaped", H.byKey("item-hypr:2") and H.byKey("item-hypr:2").children[1].children[2].children[1].props.text, "sh -c 'echo \"hi\"'")
check("hyprland comment skipped", H.byKey("item-hypr:3"), nil)
H.click(H.button("tabs.apps"))

-- Disable and enable a user entry
local original = f[USER .. "user-app.desktop"]
toggle("app:user-app.desktop", "false")
check("disable writes Hidden", string.find(f[USER .. "user-app.desktop"], "Hidden=true", 1, true) ~= nil, true)
check("toggle shows off", H.byKey("toggle-app:user-app.desktop").props.checked, false)
toggle("app:user-app.desktop", "true")
check("enable restores file", f[USER .. "user-app.desktop"], original)

-- CRLF entry keeps its line endings
toggle("app:win.desktop", "false")
check("CRLF preserved", f[USER .. "win.desktop"], "[Desktop Entry]\r\nType=Application\r\nName=Win App\r\nExec=win\r\nHidden=true\r\nX-GNOME-Autostart-enabled=false\r\n")

-- System entry: disable through a user override, then reset
local systemOriginal = f[SYSTEM .. "sys.desktop"]
toggle("app:sys.desktop", "false")
check("override created", f[USER .. "sys.desktop"] ~= nil, true)
check("system file untouched", f[SYSTEM .. "sys.desktop"], systemOriginal)
check("override hides", string.find(f[USER .. "sys.desktop"] or "", "Hidden=true", 1, true) ~= nil, true)
local systemGroup = H.button("groups.system").props.text
check("override stays in system group", string.find(systemGroup, "3", 1, true) ~= nil, true)
expand("app:sys.desktop")
H.click(H.button("actions.reset"))
check("reset removes override", f[USER .. "sys.desktop"], nil)
check("reset status", H.labelContaining("status.reset") ~= nil, true)

-- Launch options keep existing flags and can be restored
expand("app:user-app.desktop")
check("existing option shown", H.labelContaining("-silent") ~= nil, true)
H.click(H.button("actions.edit_options"))
local input = H.byKey("options-app:user-app.desktop")
input.props.onChange("-silent -nofriendsui")
input.props.onSubmit("")
H.flush()
check("options saved", string.match(f[USER .. "user-app.desktop"], "\nExec=([^\n]*)"), "/usr/bin/userapp -silent -nofriendsui %U")
H.click(H.button("actions.restore_command"))
check("command restored", f[USER .. "user-app.desktop"], original)
input = nil
H.click(H.button("actions.edit_options"))
input = H.byKey("options-app:user-app.desktop")
input.props.onChange("a;rm")
input.props.onSubmit("")
H.flush()
check("shell syntax refused", H.labelContaining("status.invalid_options") ~= nil, true)
check("file unchanged after refusal", f[USER .. "user-app.desktop"], original)
H.click(H.button("actions.cancel"))

-- Remove a user entry, with confirmation
expand("app:win.desktop")
H.click(H.buttonIn("item-app:win.desktop", "actions.remove"))
check("asks to confirm", H.labelContaining("actions.confirm_remove") ~= nil, true)
H.click(H.buttonIn("item-app:win.desktop", "actions.confirm"))
check("other entry kept", f[USER .. "user-app.desktop"], original)
check("entry removed", f[USER .. "win.desktop"], nil)

-- Services
H.click(H.button("tabs.user_services"))
check("local disabled service listed", H.byKey("item-user:demo.service") ~= nil, true)
toggle("user:demo.service", "true")
check("enable runs systemctl", table.find(H.commands, "systemctl --user enable demo.service") ~= nil, true)
check("service now enabled", H.byKey("toggle-user:demo.service").props.checked, true)
expand("user:kept.service")
H.click(H.button("actions.stop"))
check("stop runs systemctl", table.find(H.commands, "systemctl --user stop kept.service") ~= nil, true)
check("tiny memory hidden", H.labelContaining("512 KB"), nil)
H.click(H.button("tabs.system_services"))
check("system service view only", H.byKey("toggle-system:sshd.service"), nil)
check("system service listed", H.byKey("item-system:sshd.service") ~= nil, true)

-- Add an application (13 files, 4 reads at a time)
H.click(H.button("tabs.apps"))
H.click(H.find(function(n) return n.kind == "button" and n.props.tooltip == "actions.add" end))
check("installed apps listed", H.byKey("add-app7.desktop") ~= nil, true)
check("NoDisplay app hidden", H.byKey("add-hidden.desktop"), nil)
H.click(H.find(function(n) return n.kind == "button" and n.props.text == "actions.add_one" end, H.byKey("add-app7.desktop")))
check("app added", f[USER .. "app7.desktop"] ~= nil, true)
check("read concurrency capped", H.reads.peak <= 4, true)

-- Refused async reads fall back to direct reads, and reopening rescans
H.refuseReads = true
f[USER .. "late.desktop"] = "[Desktop Entry]\nType=Application\nName=Late\nExec=late\n"
onOpen(nil)
H.flush()
check("reopen rescans with refused reads", H.byKey("item-app:late.desktop") ~= nil, true)

print(("%d checks, %d failures"):format(count, failures))
if failures > 0 then error("panel tests failed") end
