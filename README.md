# Startup Manager for Noctalia

Manage common desktop startup sources from a dedicated Noctalia bar plugin.

This repository is independently maintained and is not affiliated with or
endorsed by the Noctalia or Hyprland projects.

## Features

- Inspect XDG Autostart applications, user and system systemd services, and
  commands found in the Hyprland Lua startup file.
- Enable or disable user XDG Autostart entries and user systemd services for
  future sessions.
- Add installed desktop applications to the current user's XDG Autostart
  directory.
- Set simple, app-specific launch options for user applications; for example,
  Steam's `-silent` option starts it in the tray rather than opening its main
  window after login.
- Search and sort entries, collapse user/system application groups, and view
  source details and service runtime status.
- Keep system entries, system services, and Hyprland commands view-only.

Disabling an item changes whether it starts in a future session. It does not
stop an application or service that is already running.

## Compatibility and requirements

- Noctalia v5.4 or later with plugin API 43.
- A Linux desktop session using systemd user services and XDG Autostart.
- `systemctl` for reading service state and changing user service enablement.
- Hyprland Lua configuration is read, when present, from
  `$XDG_CONFIG_HOME/hypr/config/autostart.lua` (or `~/.config/hypr/config/autostart.lua`).

Other startup mechanisms are not currently enumerated. The Hyprland reader is
intentionally conservative and recognizes simple `hl.exec_cmd("...")` calls;
it is not a general Lua parser.

## Install

Add this repository as a plugin source:

```sh
noctalia msg plugins source add startup-manager git https://github.com/magnusmk2/noctalia-startup-manager.git
```

Then open Noctalia's Plugins settings, install/enable **Startup Manager**, and
add its **Startup Manager** widget to a bar. Click the rocket icon to open the
panel. Noctalia's plugin documentation describes [plugin sources and
publishing](https://docs.noctalia.dev/noctalia/plugins/development/workflow/).

For a manual install, copy the contents of `startup-manager/` into
`$XDG_DATA_HOME/noctalia/plugins/magnus-startup-manager/` (usually
`~/.local/share/noctalia/plugins/magnus-startup-manager/`), enable the plugin in
Noctalia, and add its widget to a bar.

## Permissions and behavior

Noctalia plugins are trusted code. This plugin reads startup files and systemd
state, writes user-owned XDG Autostart files when you enable, disable, or add an
application, and invokes `systemctl --user enable|disable <unit>` when you
change a user service. It does not request administrator privileges, stop
running services, edit system files, edit Hyprland configuration, or modify
Noctalia core files. Review the source before installing it.

The inventory is a convenience view, not a complete or authoritative audit of
every mechanism that can launch software. Systemd generators, custom session
scripts, compositor plugins, and other mechanisms may not appear here.

Launch options are passed as simple space-separated arguments in the desktop
entry's `Exec` field. They are app-specific and are not a universal minimize
switch. Quoting, shell syntax, and values containing spaces are intentionally
not accepted. Steam's `-silent` flag hides the main window to the tray; Steam
client updates can change its exact startup presentation.

## Development and checks

The plugin source is in [`startup-manager/`](startup-manager/). Validate the
repository metadata and run Noctalia's plugin linter locally with:

```sh
python3 scripts/check_project.py
noctalia plugins lint startup-manager
```

The GitHub Actions workflow checks project metadata and publication contents.
The Noctalia linter is run locally against the installed Noctalia CLI because
the host application is not installed in the GitHub runner image.

## Releases

The version in `startup-manager/plugin.toml` is the release version. Tags use
`v<version>` (for example, `v0.4.0`). A tagged release contains a source archive
and its SHA-256 checksum.

See [CHANGELOG.md](CHANGELOG.md) for changes and [SECURITY.md](SECURITY.md) for
vulnerability reporting.

## License

The project is licensed under the [MIT License](LICENSE).
