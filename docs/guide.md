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
  libpam0g-dev libssl-dev libvpx-dev libopenh264-dev libva-dev \
  libturbojpeg0-dev
```

A browser with WebSocket and WebCodecs support, plus `mkcert` on the Linux machine and its root CA imported on the client device. 

For Linux distribution support and the QEMU test matrix, see [Testing on VMs](./testing-vms.md).

The browser client also works on macOS; see [macOS](./macos.md). 

You can install the libraries, Zig, and Zync in one step with `scripts/install.sh`.

## Install from a GitHub Release

If you do not want to build from source, install the prebuilt `.deb` for
**amd64** or **arm64** from GitHub Releases:

```bash
curl -fsSL https://im-ng.github.io/zync/install.sh | sh
```

Or run the installer from a checkout/version explicitly:

```bash
docs/public/install.sh
docs/public/install.sh --version v0.1.0
docs/public/install.sh --dry-run
```

The installer verifies the `.deb` checksum and installs it through apt/dpkg. The
package uses the default configuration (OpenH264 H.264, port 7731) and its runtime
dependencies are resolved from your distribution repositories.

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
zig build -Doptimize=ReleaseFast --summary all
```

5. Run inside the logged-in GNOME session:

```bash
./zig-out/bin/zync
```

6. Open `https://<LAN IP>:7731` and sign in with your Linux account password. Approve the GNOME sharing dialog the first time.

> [!WARNING]
> Import the mkcert root CA on each device before opening the page. Plain HTTP is only for local testing with `--listen 127.0.0.1 --insecure-http`; never use it on a LAN address with a real password.

## Debian package

Install a released package with `docs/public/install.sh` (or the site
`install.sh` served at https://im-ng.github.io/zync/install.sh), or build and install a package locally:

```bash
scripts/build-deb.sh
sudo apt install "./dist/zync_0.1.0-1_$(dpkg --print-architecture).deb"
```

The package installs the binary, tray icon, and the systemd user service enabled for `graphical-session.target`. It uses the default OpenH264 H.264 configuration; hardware H.264 remains opt-in.

Install `gnome-shell-extension-appindicator` if the tray icon does not appear. Log out and back in, or start it now:

```bash
systemctl --user daemon-reload
systemctl --user start zync.service
systemctl --user status zync.service
```

The tray icon shows **Zync** in the top bar with **Open in browser** and **Quit Zync** menu items. A desktop notification shows the server URL on startup.

## Running from the checkout

For a quick default development run (Debug build, default OpenH264 encoder):

```bash
scripts/dev-default.sh
scripts/dev-default.sh --debug
scripts/dev-default.sh --listen 127.0.0.1 --insecure-http
```

`scripts/run-local.sh` builds in ReleaseFast and runs Zync. Pass flags directly
or after `--` when needed, for example:

```bash
scripts/run-local.sh --listen 127.0.0.1 --insecure-http
scripts/run-local.sh --video h264 --gpu vaapi
scripts/run-local.sh --video h264 --gpu cpu
scripts/run-local.sh --video tiles
```

## Video modes

- **`h264` (default):** H.264 with WebCodecs.
  - `--gpu cpu` (default) uses OpenH264 software encoding: ~30–50 MB at 1080p, ~5 ms/frame on a 6-core desktop CPU. It requires `libopenh264-dev` at build time.
  - `--gpu auto` tries direct VA-API on Intel/AMD, then dynamically loaded NVENC on NVIDIA, and fails if neither hardware encoder is available.
  - `--gpu vaapi` and `--gpu nvenc` select one direct hardware backend and fail if it is unavailable.
  - Nothing falls back between OpenH264 and the hardware encoders automatically.
- **`vp9` (optional):** VP9 using libvpx software encoding and WebCodecs. Select it with `--video vp9`; `--gpu` is ignored. It allocates about 120 MB at init and ~180 MB while encoding 1080p, but gives better compression than VP8. Zync never falls back to H.264.
- **`vp8` (optional):** VP8 using libvpx and WebCodecs. Select it with `--video vp8`; it keeps the libvpx working set around 60–80 MB at 1080p. Zync never falls back between codecs automatically.
- **`tiles` (experimental):** changed 256×256 JPEG tiles, similar to VNC/SPICE. 
  It uses `libturbojpeg` and requires a build with its development files. It is not the default, and the packaged service uses OpenH264 H.264 by default.

> [!NOTE]
> Zync does not implement video encoding itself. Default CPU H.264 encoding uses OpenH264 (BSD-2-Clause). Direct hardware H.264 uses libva/libva-drm (MIT) for VA-API or dynamically loads the NVIDIA driver's NVENC interface; the vendored NVIDIA `nvEncodeAPI.h` header is MIT. Optional VP9/VP8 use libvpx (BSD-3-Clause), and tile mode uses libturbojpeg (BSD-3-Clause). No GPL libraries are linked: x264 and FFmpeg have been removed, and the dormant x264 wrapper is never called. See [Video encoding and library licenses](./limitations.md#video-encoding-and-library-licenses).

Check the active mode in the log:

```text
zync: video encoder: cpu (openh264)
zync: video encoder: vaapi (gpu)
zync: video encoder: nvenc (gpu)
zync: video encoder: vp9 (libvpx)
zync: video encoder: vp8 (libvpx)
```

The first line is the default OpenH264 path; the GPU lines appear when hardware H.264 is explicitly selected with `--gpu auto`/`vaapi`/`nvenc`; `vp9 (libvpx)` and `vp8 (libvpx)` appear when selected with `--video vp9`/`vp8`; `tiles (jpeg)` appears only with `--video tiles`.

## Current limits

| Area | Status |
| ---- | ------ |
| Gateway CLI, capture, input, HTTPS, logout | Working |
| Tray icon, startup notification, Debian package, login service | Working |
| H.264 mode (OpenH264) | Default; requires `libopenh264-dev` at build time; ~30–50 MB at 1080p |
| Hardware H.264 path | Opt-in with `--gpu auto`/`vaapi`/`nvenc`; direct VA-API verified on Intel UHD 630, direct NVENC compile/load verified (requires NVIDIA runtime for testing) |
| VP9 / VP8 modes | Optional `--video vp9` / `--video vp8`; require `libvpx` at build time |
| Tile mode | Experimental; requires `libturbojpeg` at build time; not default |
| Metadata cursor overlay, adaptive bitrate | Not implemented |
| Smooth 60 fps on GNOME 48.7 portal | Backported Mutter patch available; log out/in after installing the user-level override |
| Lock screen or login screen access | Lock screen is not available. GDM login screen is available experimentally via `scripts/setup-prelogin.sh`; see [Experimental](./experimental.md#pre-login-access). |

See [Limitations](./limitations.md) for the full list of current gaps and [Decisions](./decisions.md) for reasons and alternatives.

## See also

- [API](./api.md) — the exact command surface.
- [Operations](./operations.md) — how to run it at login.
- [Architecture](./architecture.md) — how the pieces fit.
- [Decisions](./decisions.md) — why the design looks like this.
