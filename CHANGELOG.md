# Changelog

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
