---
title: Operations
description: "Run, verify, troubleshoot, and remove Zync."
---

# Operations

## Verification

```bash
zig fmt --check build.zig build-common.zig build-linux.zig build-macos.zig build.zig.zon src
zig build
zig build test
zig build test -Doptimize=ReleaseSafe
bun install --frozen-lockfile
bun run docs:build
```

On macOS, `zig build` also builds `zync-spike` and discovers Homebrew
`openssl@3`/`openssl@4` (override with `ZYNC_OPENSSL_LIB_DIR`). Grant Screen
Recording and input-control permission before verifying capture/input; see
[macOS](./macos.md).

## Running at login

The `.deb` installs a systemd user unit and enables it at graphical login. Start
it now or inspect it:

```bash
systemctl --user daemon-reload
systemctl --user start zync.service
systemctl --user status zync.service
journalctl --user -u zync.service -b
```

For a manual checkout install, generate the unit yourself:

```bash
mkdir -p ~/.config/systemd/user
./zig-out/bin/zync systemd-unit > ~/.config/systemd/user/zync.service
systemctl --user daemon-reload
systemctl --user enable --now zync
```

`scripts/install.sh` installs dependencies, Zig, the binary, icon, and user
service. Remove the package with `sudo apt remove zync`; remove remaining user
files (`~/.config/zync`, per-user units, icon, restore token) with
`sudo zync-remove` or `sudo scripts/remove.sh`. Use `--dry-run` to preview.

## Build options

Flags and environment variables are listed in [API](./api.md). Key options:
`--listen`, `--port`, `--cert`, `--key`, `--video h264|vp9|vp8|tiles`,
`--gpu auto|vaapi|nvenc|cpu`, `--fps`, `--max-bitrate`, and `--debug`.
`-Dgpu=false` disables hardware H.264 at build time.

## Tray, diagnostics, and shutdown

- The tray menu provides **Open in browser**, the server URL, **Quit Zync**, and
  **Control panel** when `zync-hub` is installed on `PATH`; otherwise the control-panel action opens the browser.
- A startup notification shows the server URL.
- `zync doctor` checks session type, D-Bus, PipeWire, portal, certificate, clipboard tools (`wl-paste`/`wl-copy`), and port.
- `--debug` / `ZYNC_DEBUG=1` enables per-second capture, encoder, and sender logs.
- `Ctrl+Alt+Shift` releases input to the browser.
- `Ctrl+C`, `SIGTERM`, and `SIGHUP` close capture, encode, input, and portal session cleanly.
- `/logout` ends the browser session and clears its cookie.

## Troubleshooting

- **Port `7731` in use:** stop the other Zync process or service; the listener is exclusive.
- **No tray icon:** install `gnome-shell-extension-appindicator`; the service still works without it.
- **Portal dialog repeats:** check that `~/.config/zync/restore-token` is writable.
- **Clipboard unavailable on Linux:** install `wl-clipboard` (`sudo apt-get install wl-clipboard`), restart Zync, and check `zync doctor` for `wl-paste` and `wl-copy`. Clipboard sync also requires the service to run inside the Wayland session with clipboard data-control access.
- **Jitter around 30–45 fps on GNOME 48.7:** the optional Mutter backport below helps; GNOME 51.2+ has the upstream fix.
- **OpenH264 unavailable:** install `libopenh264-dev` and rebuild.
- **Hardware H.264 unavailable:** install `libva-dev` and rebuild, or ensure the NVIDIA driver provides `libnvidia-encode.so.1` and `libcuda.so.1`; use `--gpu cpu` for software H.264.
- **Memory growth:** check the active encoder in the log and browser decode queue; Zync releases capture buffers when the last viewer disconnects.
- **Prelogin issues:** see [Experimental](./experimental.md#pre-login-access). The site login page labels whether it expects the pre-login passkey or the Linux account password.

### Mutter 48.7 frame-limiter patch

Optional; skipped on GNOME 51.2+. The backport lives in `scripts/mutter/`.
`scripts/mutter/apply.sh` builds and installs it. For a user-only install:

```bash
mkdir -p ~/.local/lib/zync-mutter
cp .mutter-build/mutter-48.7/build/src/libmutter-16.so.0.0.0 ~/.local/lib/zync-mutter/
patchelf --set-rpath '$ORIGIN:/usr/lib/x86_64-linux-gnu/mutter-16' \
  ~/.local/lib/zync-mutter/libmutter-16.so.0.0.0
ln -sfn libmutter-16.so.0.0.0 ~/.local/lib/zync-mutter/libmutter-16.so.0
mkdir -p ~/.config/systemd/user/org.gnome.Shell@wayland.service.d
printf '[Service]\nEnvironment=LD_LIBRARY_PATH=%s\n' "$HOME/.local/lib/zync-mutter" \
  > ~/.config/systemd/user/org.gnome.Shell@wayland.service.d/10-zync-mutter.conf
```

Log out and back in so GNOME Shell loads the override.

## Security

- Use HTTPS on a trusted LAN or WireGuard network; keep port `7731` off the public internet.
- Anyone who can sign in controls the unlocked desktop.
- Sessions expire, failed logins are delayed per address, active connections are capped at 32, TLS handshake timeout is 10 seconds, and idle connections close after 30 seconds.
- Keep the mkcert root private key private. Review [Licenses](./licenses.md) before redistributing binaries.

## See also

- [Guide](./guide.md) — setup
- [API](./api.md) — flags and endpoints
- [Limitations](./limitations.md) — gaps and test limits
- [Testing on VMs](./testing-vms.md) — cross-distro checks
