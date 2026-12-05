# Startup Manager

Choose what starts when you sign in, from a bar icon. The panel lists XDG
Autostart apps, user and system systemd services, and Hyprland startup
commands. For each entry it shows whether the entry will start, the reason if
it will not, and whether it is running now.

## Plugin

| Field | Value |
| --- | --- |
| ID | `magnus/startup-manager` |
| Entries | bar widget: `startup`; panel: `manager` |

Open the panel from a keybind or script:

```sh
noctalia msg panel-toggle magnus/startup-manager:manager
```

Pass `apps`, `user_services`, `hyprland`, `system_services` or `add-apps` as a
second argument to open a specific tab, or to go straight to adding an app.

## Requirements

`systemctl` (systemd) must be on `PATH`. Autostart apps are launched by
`systemd-xdg-autostart-generator` through `xdg-desktop-autostart.target`. The
panel warns you if that target is not active in your session.

## Usage

Add the **Startup Manager** widget (`startup`) to a bar and click its rocket
icon.

- **Apps:** the switch turns an entry on or off for your next sign-in. Turning
  an entry off writes `Hidden=true`, which systemd honours, and
  `X-GNOME-Autostart-enabled=false` for GNOME-style tools. System entries
  from `/etc/xdg/autostart` are changed through a user copy in
  `~/.config/autostart` with the same name, so no administrator access is
  needed. **Reset to system default** deletes that copy. Use **+** to add an
  installed application.
- **Why an entry will not start:** the panel applies the same rules as
  systemd. It flags entries whose `TryExec` program is missing, entries
  limited to other desktops by `OnlyShowIn` or `NotShowIn`, entries left to
  GNOME Session by `X-GNOME-Autostart-Phase`, and entries marked
  `X-systemd-skip`.
- **Running state:** the panel reads each entry's own
  `app-<name>@autostart.service` unit and shows its memory use when the app is
  running.
- **Launch options:** for your own entries, edit the flags between the
  program and its file placeholders, such as Steam's `-silent`. The first
  command the plugin replaces is kept, so **Restore original command** can
  undo the change. Commands that use quoting can only be edited by hand.
- **Services:** the switch enables or disables a user service for future
  sessions. Details also offer **Start now**, **Stop now** and **Restart**.
  System services and Hyprland commands are view only.
- **Details:** open or reveal the source file, and see the systemd unit and
  the command.

Turning an entry off does not stop a running app or service.
