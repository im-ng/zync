---
title: Operations
description: "Run Zync daily: systemd user service, tray icon, diagnostics with zync doctor, logs, troubleshooting, upgrades, and LAN security guidance."
---

# Operations

Zync is built with Zig 0.17.0. Bun is only needed for the documentation site. Build on the Linux machine, because the server links GNOME's own system libraries.

## Verification

```bash
zig fmt --check build.zig build.zig.zon src examples
zig build
zig build test
zig build test -Doptimize=ReleaseSafe
bun install --frozen-lockfile
bun run docs:build
```

The checks mirror CI. Do not weaken a gate to get green.

For cross-distro checks in QEMU VMs, follow [Testing on VMs](./testing-vms.md).

## Build options

| Option                          | Effect                                                                                                                              |
| ------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------- |
| `-Doptimize=ReleaseFast`        | Recommended for normal running.                                                                                                     |
| `-Dgpu=true\|false`             | Force or disable the FFmpeg GPU backend. When FFmpeg development files are missing, Zync builds CPU-only with stubs and still runs. |
| `--gpu auto\|vaapi\|nvenc\|cpu` | Choose the runtime encoder backend.                                                                                                 |
| `--video h264\|tiles`           | Choose H.264 (default) or experimental JPEG tile updates. Tile mode needs `libturbojpeg` development files at build time.           |
| `--fps N`                       | Encoder target rate; default 60. Portal capture requests at least 60.                                                               |
| `--debug` / `ZYNC_DEBUG`        | Print per-second `zync-diag` capture, encoder, and sender diagnostics. Off by default.                                              |

The default service uses `--video h264` and `--gpu auto`. On this machine it selects `vaapi (gpu)`. The package build includes GPU H.264 when FFmpeg development files are available; tile mode is built only when `libturbojpeg` development files are found.

## Running at login

Zync must run inside the graphical session. A systemd user unit does that.

### Debian package

Build the Debian package and install it:

```bash
scripts/build-deb.sh
sudo apt install ./dist/zync_0.1.0-1_amd64.deb
```

The package installs `/usr/bin/zync`, the hicolor icon, `/usr/lib/systemd/user/zync.service`, and the global enable symlink `/etc/systemd/user/graphical-session.target.wants/zync.service`. 

The service starts at the next graphical login. On a running session:

```bash
systemctl --user daemon-reload
systemctl --user start zync.service
systemctl --user status zync.service
```

`gnome-shell-extension-appindicator` is recommended for the tray icon. 

Remove the package with `sudo apt remove zync`.

### Local checkout or script install

```bash
zync systemd-unit > ~/.config/systemd/user/zync.service
systemctl --user daemon-reload
systemctl --user enable --now zync
```

`scripts/install.sh` also installs the icon and user unit automatically.

Create the mkcert certificate first. See the [guide](./guide.md).

## Tray icon and notification

While running, Zync exports a **StatusNotifierItem** on the session bus (`org.kde.StatusNotifierItem-<pid>-1`, object `/StatusNotifierItem`) with a small **com.canonical.dbusmenu** menu at `/MenuBar`:

- The GNOME top bar shows a **Zync** icon and label when `gnome-shell-extension-appindicator` is active.
- **Open in browser** runs `xdg-open` with the server URL.
- The menu also shows the current server URL.
- **Quit Zync** triggers the same graceful shutdown as `SIGTERM`.
- On startup, Zync sends an `org.freedesktop.Notifications` notification with the server URL so the service is visible even before a browser connects.

The tray is best-effort: if the session bus or notification daemon is unavailable, the server still runs and logs the reason.

## Session and approval tokens

The first portal session shows one GNOME approval dialog. Zync saves the restore token in `~/.config/zync/restore-token` and reuses it on later starts. The token is passed only to `RemoteDesktop.SelectDevices`; a rejected token falls back to a fresh session.

## Input and shutdown

- Click the streamed canvas to focus input. `Ctrl+Alt+Shift` releases input.
- `Ctrl+C`, `SIGTERM`, and `SIGHUP` stop the server, wake and join active connections, stop capture and encoding, and send `Session.Close` to the portal.
- The viewer's **Log out** button ends the session and clears the cookie.

## Optional step 

> [!IMPORTANT]
> This step is tested for increase the cap on the Mutter. But not needed anymore.

### Mutter 48.7 frame-limiter patch

GNOME 48.7/Mutter rejects frames with a strict early-frame timestamp test, which produces uneven ~40 fps portal capture. The upstream fix (nearest-interval rounding, GNOME 51.2) is backported in `scripts/mutter/0001-screen-cast-round-frame-interval.patch`.

On a normal Debian/Ubuntu desktop, `scripts/mutter/apply.sh` downloads the matching Mutter source, applies the patch, builds `libmutter-16-0`, and installs it. If root is not available, the patched library can be installed for the user session only:

```bash
# Build the patched libmutter-16.so.0.0.0 (source in .mutter-build/mutter-48.7)
mkdir -p ~/.local/lib/zync-mutter
cp .mutter-build/mutter-48.7/build/src/libmutter-16.so.0.0.0 ~/.local/lib/zync-mutter/
patchelf --set-rpath '$ORIGIN:/usr/lib/x86_64-linux-gnu/mutter-16' \
  ~/.local/lib/zync-mutter/libmutter-16.so.0.0.0
ln -sfn libmutter-16.so.0.0.0 ~/.local/lib/zync-mutter/libmutter-16.so.0
mkdir -p ~/.config/systemd/user/org.gnome.Shell@wayland.service.d
printf '[Service]\nEnvironment=LD_LIBRARY_PATH=%s\n' \
  "$HOME/.local/lib/zync-mutter" \
  > ~/.config/systemd/user/org.gnome.Shell@wayland.service.d/10-zync-mutter.conf
systemctl --user daemon-reload
```

A Wayland GNOME Shell cannot restart in place. Log out and back in (or reboot) so the service loads the patched `libmutter`. After login, move a window and check the Zync log with `--debug`/`ZYNC_DEBUG=1`: `cap_fps` should rise toward 60 and `gap_max` should stay near one frame interval. Revert by removing the systemd drop-in and logging out/in again, or reinstall the stock package.

## Troubleshooting

- **Jitter or FPS around 30–45:** start with `--debug` (or `ZYNC_DEBUG=1`) and check the server log for `cap_fps` and `enc fps`. If they match, the portal source is the limit. On GNOME 48.7/Mutter apply the frame-limiter patch above and log out/in; GNOME 51.2+ has the fix upstream.
- **GPU unavailable:** install `libavcodec-dev libavutil-dev libswscale-dev libva-dev`, or use `--gpu cpu`. The stub build prints the missing library reason. A local development copy extracted under `~/.cache/zync-deps/root` is also detected automatically when the system development packages are absent.
- **Memory growth in a browser tab:** the client bounds its H.264 decode queue and tile queue, then requests a fresh keyframe/full refresh. If memory still grows, check whether the server is in the CPU x264 fallback (it prints `video encoder: cpu (x264)`); installing the FFmpeg development packages keeps it on the GPU path.
- **Server memory usage:** Zync keeps fixed buffers mapped. In 1080p GPU mode, expect about 120 MB RSS after the first frames: four PipeWire Dmabufs (~32 MiB), three capture buffers (~24 MiB), four encoded slots (~8 MiB), and encoder/driver buffers. It should stay flat. If RSS grows continuously, run `cat /proc/$(pgrep -x zync)/smaps_rollup` and check the largest mappings.
- **Tile mode unavailable:** install `libturbojpeg0-dev`, or use `--video h264`.
- **Portal dialog returns every time:** check `~/.config/zync/restore-token` is writable and that the session was accepted.
- **No input:** approve the RemoteDesktop portal permission and click the canvas; verify with the log's injector diagnostics.
- **Tray icon missing:** install `gnome-shell-extension-appindicator`, check the log for `tray icon ready`, and query `gdbus call --session --dest org.kde.StatusNotifierWatcher --object-path /StatusNotifierWatcher --method org.freedesktop.DBus.Properties.Get org.kde.StatusNotifierWatcher RegisteredStatusNotifierItems`.
- **Service did not start after installing the package:** check `systemctl --user status zync.service` and `journalctl --user -u zync.service -b`. Ensure the mkcert certificate exists and that you are in the graphical session.

## Configuration

`configs/.env` at the repository root lists the environment variables. Flags win over them. Run `zync --help` for the full list.

## Security

- Keep HTTPS on. Plain HTTP is only for development on a loopback address.
- Active connections are capped at 32. TLS handshakes have a 10-second deadline, and idle HTTP/WebSocket connections close after 30 seconds without inbound traffic.
- Anyone who can log in gets full control of the unlocked desktop.
- Keep mkcert's root private key on the Linux machine.
- Review the licensing of x264 and FFmpeg before distributing binaries; see [Decisions](./decisions.md).

## Trade-offs and limits

There is no coverage or benchmark job yet. Add one only with a reason, and mirror it in CI in the same pass.

## See also

- [API](./api.md) — commands and flags.
- [Decisions](./decisions.md) — key choices and known limits.
- [Testing on VMs](./testing-vms.md) — Debian, Ubuntu, Mint, and Arch checks.
- [macOS](./macos.md) — browser client and native server plan.
- [Architecture](./architecture.md) — why the server must run in the session.
