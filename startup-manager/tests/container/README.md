# Container test desktop

A disposable CachyOS desktop for clicking through the panel without touching
the host session: rootless Podman, systemd as init, no network, a headless
Sway output (1600x1000), Noctalia, and the plugin mounted read-only.

```sh
podman build -t startup-test -f tests/container/Containerfile tests/container
tests/container/start.sh        # (re)creates container stm-test, ~2 s to a running shell
tests/container/click.sh 1000 564 2   # first run: dismiss Noctalia's welcome dialog
tests/container/click.sh 1455 20      # bar rocket icon: opens the panel
tests/container/shot.sh /tmp/p.png "720,30 760x600" 80   # screenshot (optional crop, scale %)
tests/container/u.sh wtype "text"     # type; u.sh runs any command as the test user
podman rm -f stm-test           # clean up
```

`setup.sh` seeds test entries (a user entry, a system entry, a KDE-only entry
and one with a missing `TryExec`) and a bar with the Startup Manager widget.
After editing the plugin, copy files from `/plugin` into the test user's
plugin folder (`u.sh cp /plugin/panel.luau ~/.local/share/noctalia/plugins/magnus-startup-manager/`);
Noctalia reloads them.

Container workarounds, all inside the container only:

- `dbus-broker` cannot start rootless; the image uses `dbus-daemon-units`.
- `user@1000.service` cannot resolve the user, so `start.sh` runs the user
  manager as a transient system service with `Delegate=yes` (retried once; the
  first start can fail).
- `polkitd` cannot drop privileges, so it is masked; otherwise logind's polkit
  checks stall Noctalia for 25 s at a time.
- Headless Sway has no pointer. `vpointer.py` keeps one
  `wlr-virtual-pointer-v1` device alive and reads `click X Y` / `scroll X Y N`
  from a FIFO; `click.sh` writes to it. Nothing reaches host input devices.
