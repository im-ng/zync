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
| `-Dgpu=true\|false`             | Disable direct hardware H.264 backends with `false` (uses the Zig hardware stub). VA-API needs `libva-dev`; NVENC loads the NVIDIA driver at runtime. |
| `--gpu auto\|vaapi\|nvenc\|cpu` | H.264 backend when `--video h264`: `cpu` (default) selects OpenH264 software encoding; `auto` tries direct VA-API then dynamically loaded NVENC and stays hardware-only; `vaapi`/`nvenc` force one direct hardware backend. Never auto-falls back between backends. |
| `--video h264\|vp9\|vp8\|tiles` | Choose default H.264 (OpenH264 on CPU, or direct hardware with `--gpu auto`/`vaapi`/`nvenc`), optional VP9/VP8 (need `libvpx`), or experimental JPEG tiles (needs `libturbojpeg`). |
| `--fps N`                       | Encoder target rate; default 60. Portal capture requests at least 60.                                                               |
| `--debug` / `ZYNC_DEBUG`        | Print per-second `zync-diag` capture, encoder, and sender diagnostics. Off by default.                                              |

The default service uses H.264 with OpenH264 software encoding (`--video h264 --gpu cpu`) and requires no GPU. Hardware H.264 is opt-in: `--gpu auto`/`vaapi`/`nvenc` use direct VA-API or dynamically loaded NVENC and fail if unavailable, with no fallback to OpenH264. VP9/VP8 are opt-in via `--video vp9`/`--video vp8`. x264 and FFmpeg have been removed. The package build includes VA-API when `libva-dev` is available, OpenH264 when `libopenh264-dev` are available, VP9/VP8 when `libvpx-dev` is available, and tile mode only when `libturbojpeg` development files are found; NVENC needs only the NVIDIA runtime driver on the target machine.

## Running at login

Zync must run inside the graphical session. A systemd user unit does that.

### Install from a GitHub Release

GitHub Releases publish prebuilt Debian packages for **amd64** and **arm64**
plus an `install.sh` asset and `.sha256` checksums. Install the latest release
from any machine with `curl`, `sha256sum`, and sudo:

```bash
curl -fsSL https://im-ng.github.io/zync/install.sh | sh
```

From a checkout or with a specific tag:

```bash
docs/public/install.sh
docs/public/install.sh --version v0.1.0
docs/public/install.sh --dry-run
```

The installer verifies the package checksum, installs it with apt/dpkg, and
reloads/starts the user service when a session bus is available. The release
packages use the default OpenH264 H.264 configuration and are built with baseline CPU
targets; see [SECURITY.md](../SECURITY.md) for checksum and attestation checks.

### Build a local Debian package

Build the Debian package and install it:

```bash
scripts/build-deb.sh
sudo apt install "./dist/zync_0.1.0-1_$(dpkg --print-architecture).deb"
```

The package installs `/usr/bin/zync`, the hicolor icon, `/usr/lib/systemd/user/zync.service`, and the global enable symlink `/etc/systemd/user/graphical-session.target.wants/zync.service`. 

The service starts at the next graphical login. On a running session:

```bash
systemctl --user daemon-reload
systemctl --user start zync.service
systemctl --user status zync.service
```

`gnome-shell-extension-appindicator` is recommended for the tray icon. 

Remove the package with `sudo apt remove zync`. The package's `prerm`/`postrm` scripts stop active user services, reload systemd user managers, refresh the icon cache, and remove the packaged unit, global enable symlink, and any stale Zync links.

To delete all Zync references, including `~/.config/zync` (certificate, private key, and portal restore token), per-user systemd units, the user icon, and any manual-install files:

```bash
sudo zync-remove
# or from a checkout, which also works for scripts/install.sh installs:
sudo scripts/remove.sh
```

Preview the cleanup with `scripts/remove.sh --dry-run`. By default it cleans the invoking user's home (or all normal users when run as root without `SUDO_USER`); pass `--user NAME` to target one account.

### Local checkout or script install

For a quick development run from a checkout, use `scripts/dev-default.sh`. It
builds the default Debug binary and starts Zync with default settings (OpenH264
H.264, port 7731); extra arguments go to Zync. `scripts/run-local.sh` is the
ReleaseFast equivalent.

```bash
scripts/dev-default.sh
scripts/dev-default.sh --debug
```

```bash
zync systemd-unit > ~/.config/systemd/user/zync.service
systemctl --user daemon-reload
systemctl --user enable --now zync
```

`scripts/install.sh` also installs the icon and user unit automatically. To remove a script install and all user references, run `sudo scripts/remove.sh` (or remove the specific files under `~/.local` and `~/.config`).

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
- **Default OpenH264 unavailable:** install `libopenh264-dev` and rebuild. If OpenH264 is absent the build uses its Zig stub, and the default `--video h264 --gpu cpu` reports the missing library reason. Zync does not fall back to another codec.
- **GPU unavailable:** install `libva-dev` and rebuild for VA-API with `--video h264 --gpu auto/vaapi/nvenc`, or ensure the NVIDIA driver provides `libnvidia-encode.so.1` and `libcuda.so.1` for NVENC (NVENC API 12.1+, Linux driver 530.41 or newer). `--video h264 --gpu auto` fails when neither direct hardware encoder is available; it never falls back to OpenH264. Use `--gpu cpu` (the default) for OpenH264 software H.264, or `--video vp9`/`--video vp8` for libvpx. The stub build prints the missing library reason. A local development copy extracted under `~/.cache/zync-deps/root` is also detected automatically when the system development packages are absent.
- **Memory growth in a browser tab:** the client bounds its video decode queue and tile queue, then requests a fresh keyframe/full refresh. If memory still grows, check the active encoder in the log (`cpu (openh264)` by default, `vaapi (gpu)` / `nvenc (gpu)` for hardware H.264, or `vp9 (libvpx)` / `vp8 (libvpx)` for libvpx).
- **Server memory usage:** While a viewer is connected, Zync keeps fixed buffers mapped. At 1080p the fixed buffer budget is roughly 40 MiB: two PipeWire Dmabufs (~16 MiB), two capture buffers (~16 MiB), four encoded slots (~4 MiB), and the I420/encoder/sender buffers (~5 MiB). The default OpenH264 encoder adds roughly 30–50 MiB at 1080p, for about 75–95 MiB total RSS. Direct VA-API uses about 11 MiB init / 37 MiB steady on Intel UHD 630. Optional libvpx modes are heavier: VP9 allocates about 120 MiB at init and ~175–195 MiB while encoding 1080p (total ~210–240 MiB RSS), and VP8 uses ~60–80 MiB. When the last viewer disconnects, capture is paused and the dmabuf mappings, capture-slot, conversion, output buffers, and codec/library context are released; the next viewer re-creates them on demand. Memory should stay flat during streaming; if it grows continuously, run `cat /proc/$(pgrep -x zync)/smaps_rollup` and check the largest mappings.
- **Tile mode unavailable:** install `libturbojpeg0-dev`, or keep the default OpenH264 H.264 mode.
- **Connection closes immediately after login:** check whether another Zync process or the installed user service already owns port `7731` (`ss -ltnp | grep 7731`). Zync binds the port exclusively and refuses to share it, so stop the old service (`systemctl --user stop zync.service`) or the other development process before starting a new one. Two shared listeners caused login and WebSocket requests to land on different processes with separate session stores.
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
- Review [Video encoding and library licenses](./limitations.md#video-encoding-and-library-licenses) before distributing compiled binaries: Zync is Apache-2.0 and links only permissive libraries (OpenH264 BSD-2, libvpx/libturbojpeg BSD-3, libva/libdrm MIT, OpenSSL Apache-2.0, PipeWire MIT, PAM). x264 and FFmpeg are no longer linked; NVENC uses a vendored MIT header and runtime NVIDIA driver. H.264 patent licensing is separate.

## Trade-offs and limits

There is no coverage or benchmark job yet. Add one only with a reason, and mirror it in CI in the same pass.

## See also

- [API](./api.md) — commands and flags.
- [Decisions](./decisions.md) — key choices and known limits.
- [Testing on VMs](./testing-vms.md) — Debian, Ubuntu, Mint, and Arch checks.
- [macOS](./macos.md) — browser client and native server plan.
- [Architecture](./architecture.md) — why the server must run in the session.
