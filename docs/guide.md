---
title: Guide
description: "Build, install, and run Zync on a GNOME Wayland desktop or the experimental native macOS backend."
---

# Guide

## Requirements

- Linux desktop with GNOME on Wayland, `xdg-desktop-portal`, `xdg-desktop-portal-gnome`, and PipeWire.
- `gnome-shell-extension-appindicator` for the tray icon.
- Zig 0.17.0, `mkcert`, `wl-clipboard` for clipboard sync, and a browser with WebSocket + WebCodecs support.
- Build libraries on Debian/Ubuntu:

```bash
sudo apt-get install -y \
  libpipewire-0.3-dev libspa-0.2-dev libpam0g-dev libssl-dev \
  libvpx-dev libopenh264-dev libva-dev libturbojpeg0-dev \
  wl-clipboard
```

`libopenh264` enables the default H.264 path, `libvpx` enables VP8/VP9, `libva`
enables VA-API, and `libturbojpeg` enables experimental tiles. NVENC loads the
NVIDIA driver at runtime. Missing optional libraries use Zig stubs.

## Quick start from a checkout

```bash
# 1. Dependencies and Zig (source install helper)
scripts/install.sh --deps-only

# 2. Certificate for your LAN address
mkdir -p ~/.config/zync
mkcert -install
mkcert -cert-file ~/.config/zync/zync.pem \
       -key-file ~/.config/zync/zync-key.pem \
       192.168.1.50 localhost 127.0.0.1
# Import rootCA.pem from `mkcert -CAROOT` on each client device.

# 3. Build and run inside the logged-in GNOME session
zig build -Doptimize=ReleaseFast
./zig-out/bin/zync
```

Open `https://<LAN-IP>:7731`, sign in with your Linux account password, and
approve the GNOME sharing dialog the first time. The restore token is saved in
`~/.config/zync/restore-token`. For clipboard sync, install `wl-clipboard`
(`sudo apt-get install wl-clipboard`) and use the viewer's **Paste to remote**
and **Copy from remote** buttons.

> [!WARNING]
> Plain HTTP (`--insecure-http`) is only for loopback development. Do not use it
> on a LAN address.

## macOS (experimental)

Requirements: macOS 14+, Xcode Command Line Tools, Zig 0.17.0, OpenSSL 3/4
(`brew install openssl@3` or `openssl@4`), and `mkcert`. The backend uses
ScreenCaptureKit capture, asynchronous VideoToolbox H.264, CGEvent input, and
OpenDirectory login.

```bash
zig build -Doptimize=ReleaseSafe
./zig-out/bin/zync doctor
# HTTPS with a mkcert certificate in ~/.config/zync, or loopback HTTP:
./zig-out/bin/zync --listen 127.0.0.1 --port 7789 --insecure-http
```

Open `http://127.0.0.1:7789/` (or `https://<LAN-IP>:7731/`) and sign in with
your macOS account password. The viewer's **Paste to remote** and **Copy from
remote** buttons sync plain-text clipboard contents (32 KiB limit) through
`NSPasteboard`. Grant Screen Recording and input-control
permission: on macOS 27.3+ open **Privacy & Security → System & App Protection
Override**, add the app running Zync, and choose **Override System
Protections**; earlier versions use Accessibility. If Screen Recording is
missing, Zync logs the error and serves the test picture. Build an app bundle
and DMG with `./scripts/build-macos-dmg.sh`; the release workflow publishes
`Zync-<version>.dmg` as a workflow artifact; the DMG is attached to public
releases only when Apple Developer ID signing/notarization secrets are
configured. We do not own or ship official macOS binary distribution until an
Apple Developer Program account is available. The app bundle runs as a
menu-bar app with Open/Copy URL/Quit items (no Dock bounce); there is no signed
app onboarding or launchd agent yet. See [macOS](./macos.md).

## Install a package

```bash
# Released package
curl -fsSL https://zync.zerolabz.in/install.sh | sh

# Or build and install the local .deb
scripts/build-deb.sh
sudo apt install "./dist/zync_0.2.0-1_$(dpkg --print-architecture).deb"
systemctl --user start zync.service
```

The package installs `/usr/bin/zync`, the tray icon, the systemd user service
enabled at graphical login, and `/usr/bin/zync-remove`. Remove leftover user
files with `sudo zync-remove` or `sudo scripts/remove.sh` (`--dry-run` previews).

On a fresh home directory, create the mkcert certificate in `~/.config/zync`
first (see Quick start); the package does not generate TLS keys, and
`zync.service` reports `NoCertificate` without `zync.pem` and `zync-key.pem`.
For pre-login after logout/reboot, run `sudo zync-prelogin-setup` once to create
the passkey/config and enable the trigger.

## Optional: pre-login GDM access

The normal setup above serves Zync only after you are logged into GNOME. To
reach the GDM login screen before login (experimental, Debian 13 / GNOME 48):

```bash
# From the local package:
sudo zync-prelogin-setup
# Or from a checkout:
sudo scripts/setup-prelogin.sh
```

Setup asks for a **pre-login passkey** (not your Linux password). Disable GDM
automatic login in `/etc/gdm3/daemon.conf` if you want the greeter at boot, then
reboot or log out. Open `https://<LAN-IP>:7731` and follow the labeled steps:

1. Enter the **pre-login passkey** on the Zync page.
2. Sign in to GNOME at GDM with your **Linux account password**.
3. Reconnect and enter your **Linux account password** again for Zync/PAM.

Only one graphical GNOME session can be active; logging in through pre-login may
replace an existing session. See [Experimental](./experimental.md#pre-login-access)
for WireGuard, options, and limits.

## Video modes

| Mode | Behavior |
| --- | --- |
| `--video h264 --gpu cpu` (default) | OpenH264 CPU H.264; ~30–50 MB at 1080p |
| `--video h264 --gpu auto` | Direct VA-API (Intel/AMD) or NVENC (NVIDIA); fails if neither is usable |
| `--gpu vaapi` / `--gpu nvenc` | Force one direct hardware backend |
| `--video vp9` / `--video vp8` | Optional libvpx CPU codecs; VP8 uses less memory than VP9 |
| `--video tiles` | Experimental changed JPEG tiles; needs `libturbojpeg` at build time |

The Linux options above do not apply to the experimental macOS backend yet;
macOS always uses VideoToolbox H.264.

No automatic fallback occurs between encoders. The startup log identifies the
active backend (`cpu (openh264)`, `vaapi (gpu)`, `nvenc (gpu)`, `vp9 (libvpx)`,
`vp8 (libvpx)`, or `tiles (jpeg)`). See [Limitations](./limitations.md) for the
full list of limits and licenses.

## Development runs

```bash
scripts/dev-default.sh                 # Debug build, default settings
scripts/run-local.sh                   # ReleaseFast build
scripts/run-local.sh --listen 127.0.0.1 --insecure-http
```

## See also

- [API](./api.md) — flags, endpoints, frame formats
- [Operations](./operations.md) — service, diagnostics, cleanup
- [Experimental](./experimental.md) — Hub, WireGuard, GDM pre-login
- [Limitations](./limitations.md) — unsupported features and licenses
