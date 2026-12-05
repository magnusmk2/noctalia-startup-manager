# Changelog

## 1.0.1 - 2026-12-05

Includes the unreleased 1.0.0 overhaul.

- Fix turning apps off: write `Hidden=true`. systemd's XDG Autostart
  generator ignores `X-GNOME-Autostart-enabled=false`, so entries switched off
  before this release still started.
- Turn system autostart entries off through user overrides, and reset them.
- Explain why an entry will not start (`TryExec`, `OnlyShowIn`/`NotShowIn`,
  `X-GNOME-Autostart-Phase`, `X-systemd-skip`).
- Show running state and memory from each app's own autostart unit instead of
  matching names.
- Remove user entries with confirmation; start, stop and restart user services;
  open or reveal source files.
- Show flags already in an app's command as its launch options, and restore
  the original command.
- Keep CRLF line endings and other desktop-entry groups when editing.
- Native Noctalia styling (toggles, app icons, shell corner radius and close
  button settings), English translation catalogue, and a store thumbnail.
- Read sources asynchronously, at most four files at a time, to stay within
  Noctalia's per-callback CPU budget.
- Write desktop entries in place with `writeFile`; `renameFile` does not
  promise to replace an existing file.
- Add Luau unit and panel behaviour tests and a container test desktop.

## 0.4.0 - 2026-10-31

- Add per-user-application launch options for app-specific startup flags.
- Preserve each desktop entry's original command so options can be changed or
  cleared without losing its launch command.
- Place options before desktop-entry file/URL placeholders and reject shell
  syntax or quoted values.

## 0.3.0 - 2026-10-30

- First public release of the Noctalia Startup Manager plugin.
- Browse apps, user services, Hyprland startup commands, and system services
  in separate tabs.
- Add installed applications and manage user app and user service startup.
- Keep system services, system application entries, and Hyprland commands
  view-only.
- Add search, sorting, collapsible application scopes, service state, and
  source details.
