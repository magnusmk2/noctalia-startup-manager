# Startup Manager

Manage user applications and services that start with your desktop session,
from a Noctalia bar icon.

## What it manages

- **Apps:** add an installed application to your user XDG Autostart folder, and
  enable or disable user autostart entries. Changes affect the next login.
- **User services:** enable or disable systemd user services for future user
  sessions. This does not stop a service that is already running.
- **System entries and Hyprland:** inspect system-wide autostart entries,
  enabled system services, and compositor startup commands. These remain
  view-only because they can affect the whole desktop or require administrator
  access.

The panel includes search, sorting, collapsible user/system application groups,
source details, live service state, and refresh. It does not stop running apps
or services when disabling their next-login startup.

## Install

Install or copy `magnus-startup-manager` into
`$XDG_DATA_HOME/noctalia/plugins/`, enable it in Noctalia, then add the
**Startup Manager** widget to a bar. Click its rocket icon to open the panel.

The plugin invokes `systemctl --user` to enable or disable user services and
writes only user-owned XDG Autostart files. It does not modify system files,
Hyprland configuration, or Noctalia core files.
