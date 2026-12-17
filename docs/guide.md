---
title: Guide
description: "Build and run Zync on a Linux GNOME Wayland desktop: install dependencies, create an mkcert HTTPS certificate, start the server, and sign in from a browser."
---

# Guide

## Prerequisites

Build and run on the Linux desktop that owns the GNOME session:

- Linux with GNOME on Wayland, `xdg-desktop-portal`, `xdg-desktop-portal-gnome`, and PipeWire.
- `gnome-shell-extension-appindicator` for the Zync tray icon in the GNOME top bar.
- Zig 0.17.0.
- Development libraries on Debian/Ubuntu:

```bash
sudo apt-get install -y \
  libpipewire-0.3-dev libspa-0.2-dev \
  libpam0g-dev libssl-dev libx264-dev \
  libavcodec-dev libavutil-dev libswscale-dev libva-dev \
  libturbojpeg0-dev
```

A browser with WebSocket and WebCodecs support, plus `mkcert` on the Linux machine and its root CA imported on the client device. 

For Linux distribution support and the QEMU test matrix, see [Testing on VMs](./testing-vms.md).

The browser client also works on macOS; see [macOS](./macos.md). 

You can install the libraries, Zig, and Zync in one step with `scripts/install.sh`.

## Set up a fresh machine

1. Install the libraries and Zig:

```bash
scripts/install.sh --deps-only
```

2. Create the HTTPS certificate:

```bash
mkdir -p ~/.config/zync
mkcert -install
mkcert -cert-file ~/.config/zync/zync.pem \
       -key-file ~/.config/zync/zync-key.pem \
       192.168.1.50 localhost 127.0.0.1
```

3. Import `rootCA.pem` from `mkcert -CAROOT` once on each device that will connect.

4. Build in release mode:

```bash
zig build --release=safe --summary all
```

5. Run inside the logged-in GNOME session:

```bash
./zig-out/bin/zync
```

6. Open `https://<LAN IP>:7731` and sign in with your Linux account password. Approve the GNOME sharing dialog the first time.

> [!WARNING]
> Import the mkcert root CA on each device before opening the page. Plain HTTP is only for local testing with `--listen 127.0.0.1 --insecure-http`; never use it on a LAN address with a real password.

## Debian package

Build and install the package:

```bash
scripts/build-deb.sh
sudo apt install ./dist/zync_0.1.0-1_amd64.deb
```

The package installs the binary, tray icon, and the systemd user service enabled for `graphical-session.target`. 

Install `gnome-shell-extension-appindicator` if the tray icon does not appear. Log out and back in, or start it now:

```bash
systemctl --user daemon-reload
systemctl --user start zync.service
systemctl --user status zync.service
```

The tray icon shows **Zync** in the top bar with **Open in browser** and **Quit Zync** menu items. A desktop notification shows the server URL on startup.

## Running from the checkout

```bash
scripts/run-local.sh
```

Pass flags after `--` when needed, for example:

```bash
scripts/run-local.sh --listen 127.0.0.1 --insecure-http
scripts/run-local.sh --video tiles
scripts/run-local.sh --gpu cpu
```

## Video modes

- **`h264` (default):** H.264 with WebCodecs. GPU mode uses VA-API on Intel/AMD or NVENC on NVIDIA, with x264 fallback.
- **`tiles` (experimental):** changed 256×256 JPEG tiles, similar to VNC/SPICE. 
  It uses `libturbojpeg` and requires a build with its development files. It is not the default, and the packaged service uses `h264` with `vaapi` on this machine.

Check the active mode in the log:

```text
zync: video encoder: vaapi (gpu)
zync: video encoder: cpu (x264)
```

The first line means GPU VA-API H.264. `tiles (jpeg)` appears only when tile mode is built and selected with `--video tiles`.

## Current limits

| Area | Status |
| ---- | ------ |
| Gateway CLI, capture, input, HTTPS, logout | Working |
| Tray icon, startup notification, Debian package, login service | Working |
| GPU H.264 path | Working (VA-API confirmed on Intel UHD 630; NVENC path present) |
| Tile mode | Experimental; requires `libturbojpeg` at build time; not default |
| Metadata cursor overlay, adaptive bitrate | Not implemented |
| Smooth 60 fps on GNOME 48.7 portal | Backported Mutter patch available; log out/in after installing the user-level override |
| Lock screen or login screen access | Not possible from a user session |

See [Limitations](./limitations.md) for the full list of current gaps and [Decisions](./decisions.md) for reasons and alternatives.

## See also

- [API](./api.md) — the exact command surface.
- [Operations](./operations.md) — how to run it at login.
- [Architecture](./architecture.md) — how the pieces fit.
- [Decisions](./decisions.md) — why the design looks like this.
