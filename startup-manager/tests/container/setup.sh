#!/bin/sh
# Runs as root inside the test container: seed entries, copy the plugin, start sway + noctalia as tester.
set -e
H=~tester
P=$H/.local/share/noctalia/plugins/magnus-startup-manager
mkdir -p $P $H/.config/autostart $H/.config/sway /etc/xdg/autostart
cp -r /plugin/. $P/ && rm -rf $P/.git
cat > $H/.config/autostart/user-sleeper.desktop <<'X'
[Desktop Entry]
Type=Application
Name=User Sleeper
Exec=/usr/bin/sleep 1d %U
X
cat > /etc/xdg/autostart/sys-sleeper.desktop <<'X'
[Desktop Entry]
Type=Application
Name=System Sleeper
Exec=/usr/bin/sleep 2d
X
printf '[Desktop Entry]\nType=Application\nName=KDE Only\nExec=/usr/bin/sleep 3d\nOnlyShowIn=KDE;\n' > /etc/xdg/autostart/kde-only.desktop
printf '[Desktop Entry]\nType=Application\nName=Not Installed\nExec=missingprog\nTryExec=missingprog\n' > /etc/xdg/autostart/not-installed.desktop
cat > $H/.config/sway/config <<'X'
output HEADLESS-1 resolution 1600x1000
default_border none
X
chown -R tester:tester $H
mkdir -p $H/.config/noctalia
printf '[bar.default]\nend = [ "notifications", "volume", "startup_manager", "session" ]\n\n[widget.startup_manager]\ntype = "magnus/startup-manager:startup"\n' > $H/.config/noctalia/config.toml
chown -R tester:tester $H/.config
# Container only: polkitd cannot drop privileges in rootless podman, and logind's
# polkit checks would hang for the 25 s D-Bus timeout. Without polkit they fail fast.
systemctl mask polkit >/dev/null 2>&1 || true
rm -f /usr/share/dbus-1/system-services/org.freedesktop.PolicyKit1.service
systemctl reload dbus || true
