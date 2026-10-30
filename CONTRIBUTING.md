# Contributing

Bug reports and focused improvements are welcome. Before opening an issue,
check that it applies to the latest release and include the Noctalia version,
plugin version, relevant startup source type, and a concise reproduction.
Remove usernames, private paths, and service details that you do not want to
publish.

For code changes:

1. Keep system services, system autostart files, and Hyprland configuration
   view-only unless the project scope is discussed first.
2. Do not stop running applications or services when changing future startup
   behavior.
3. Run `python3 scripts/check_project.py` and
   `noctalia plugins lint startup-manager` before submitting.
4. Update `CHANGELOG.md` and keep the root catalog version aligned with
   `startup-manager/plugin.toml` when changing a release version.

By submitting a contribution, you agree that it may be distributed under the
MIT License in this repository.
