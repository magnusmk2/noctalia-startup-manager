-- Run: luau tests/desktop_test.luau (from the plugin directory)
local D = require("../desktop")

local failures, count = 0, 0
local function check(name: string, actual: any, expected: any)
  count += 1
  if actual ~= expected then
    failures += 1
    print(("FAIL %s\n  expected: %s\n  actual:   %s"):format(name, tostring(expected), tostring(actual)))
  end
end

local entry = "[Desktop Entry]\nName=A\nExec=a\n\n[Desktop Action new]\nName=B\nExec=b\n"

-- parse
local fields = D.parse(entry)
check("parse name", fields.Name, "A")
check("parse ignores other groups", fields.Exec, "a")
check("parse ignores localized keys", D.parse("[Desktop Entry]\nName[de]=X\nName=Y\n").Name, "Y")
check("parse CRLF", D.parse("[Desktop Entry]\r\nName=Win\r\n").Name, "Win")
check("parse spaces around =", D.parse("[Desktop Entry]\nName = Spaced\n").Name, "Spaced")

-- edit
check("edit adds key after last key", D.edit(entry, { Hidden = "true" }),
  "[Desktop Entry]\nName=A\nExec=a\nHidden=true\n\n[Desktop Action new]\nName=B\nExec=b\n")
check("edit replaces only main group", D.edit(entry, { Exec = "z" }),
  "[Desktop Entry]\nName=A\nExec=z\n\n[Desktop Action new]\nName=B\nExec=b\n")
check("edit removes key", D.edit("[Desktop Entry]\nName=A\nHidden=true\n", { Hidden = false }), "[Desktop Entry]\nName=A\n")
check("edit keeps CRLF", D.edit("[Desktop Entry]\r\nName=A\r\n", { Hidden = "true" }), "[Desktop Entry]\r\nName=A\r\nHidden=true\r\n")
check("edit keeps missing final newline", D.edit("[Desktop Entry]\nName=A", { Name = "B" }), "[Desktop Entry]\nName=B")
check("edit creates group for empty file", D.edit("", { Hidden = "true" }), "[Desktop Entry]\nHidden=true\n")
check("edit removing absent key is no-op", D.edit(entry, { Hidden = false }), entry)

-- enable / disable round trip
local disabled = D.edit(entry, D.enableChanges(false))
check("disable sets Hidden", D.parse(disabled).Hidden, "true")
check("disable sets GNOME key", D.parse(disabled)["X-GNOME-Autostart-enabled"], "false")
check("enable restores original", D.edit(disabled, D.enableChanges(true)), entry)

-- blockReason mirrors systemd-xdg-autostart-generator
local env = { desktops = { "Hyprland" }, exists = function(p: string) return p ~= "missing" end }
local function reason(text: string) return D.blockReason(D.parse("[Desktop Entry]\nExec=x\n" .. text), env) end
check("starts by default", reason(""), nil)
check("GNOME-enabled=false is ignored by systemd", reason("X-GNOME-Autostart-enabled=false\n"), nil)
check("hidden", reason("Hidden=true\n"), "hidden")
check("skip", reason("X-systemd-skip=true\n"), "skipped")
check("phase", reason("X-GNOME-Autostart-Phase=Initialization\n"), "gnome_phase")
check("tryexec missing", reason("TryExec=missing\n"), "try_exec")
check("tryexec present", reason("TryExec=present\n"), nil)
check("only KDE", reason("OnlyShowIn=KDE;\n"), "only_show_in")
check("only Hyprland", reason("OnlyShowIn=GNOME;Hyprland;\n"), nil)
check("not Hyprland", reason("NotShowIn=Hyprland;\n"), "not_show_in")
check("no exec", D.blockReason(D.parse("[Desktop Entry]\nName=x\n"), env), "no_exec")

-- unit names, checked against units seen on this machine
check("unit dashes", D.unitName("limine-snapper-notify.desktop"), "app-limine\\x2dsnapper\\x2dnotify@autostart.service")
check("unit dots", D.unitName("io.github.enginkirmaci.lumux.desktop"), "app-io.github.enginkirmaci.lumux@autostart.service")

-- Exec splitting and launch options
local steam = D.splitExec("/usr/bin/steam -silent %U")
check("split program", steam and steam.program, "/usr/bin/steam")
check("split existing options", steam and steam.options, "-silent")
check("split codes", steam and steam.codes, "%U")
check("split refuses quotes", D.splitExec("sh -c 'x'"), nil)
check("compose keeps codes last", (D.composeExec(steam :: any, "-silent -nofriendsui")), "/usr/bin/steam -silent -nofriendsui %U")
check("compose clears options", (D.composeExec(steam :: any, "")), "/usr/bin/steam %U")
check("compose refuses shell", select(2, D.composeExec(steam :: any, "a;rm")), "invalid_options")
local changes = D.launchOptionChanges({ Exec = "/usr/bin/steam -silent %U" }, "-silent")
check("no duplicate flag", changes and changes.Exec, "/usr/bin/steam -silent %U")
check("remembers original", changes and changes[D.ORIGINAL_EXEC_KEY], "/usr/bin/steam -silent %U")
local again = D.launchOptionChanges({ Exec = "/usr/bin/steam -x %U", [D.ORIGINAL_EXEC_KEY] = "/usr/bin/steam %U" }, "")
check("keeps first original", again and again[D.ORIGINAL_EXEC_KEY], "/usr/bin/steam %U")
check("complex exec refused", select(2, D.launchOptionChanges({ Exec = "sh -c 'x'" }, "")), "complex_exec")
local restore = D.restoreChanges({ Exec = "b", [D.ORIGINAL_EXEC_KEY] = "a" })
check("restore exec", restore and restore.Exec, "a")
check("restore without original", D.restoreChanges({ Exec = "b" }), nil)

-- formatBytes
check("bytes MB", D.formatBytes(212791296), "203 MB")
check("bytes small MB", D.formatBytes(1658880), "1.6 MB")
check("bytes nil", D.formatBytes(nil), nil)

print(("%d checks, %d failures"):format(count, failures))
if failures > 0 then error("tests failed") end
