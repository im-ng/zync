<p align="center">
  <img src="./docs/resources/zync.png" alt="Zync logo" width="128" height="128">
</p>

<h1 align="center">zync</h1>

<p align="center"><strong>A lightweight remote desktop server in Zig (0.6 MB)</strong></p>

<p align="center">
  <a href="https://github.com/im-ng/zync/actions/workflows/ci.yml"><img src="https://github.com/im-ng/zync/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-Apache--2.0-blue.svg" alt="License: Apache-2.0"></a>
</p>

Zync is a local remote desktop server for GNOME Wayland, shipped as one small Zig
binary. The stripped ReleaseFast build is under 1 MB, so there is no runtime
bundle to ship and nothing to install on the client.

It runs inside your logged-in desktop, captures the screen through GNOME's
portals and PipeWire, and streams H.264 video over HTTPS to a browser on your
LAN using OpenH264 by default. Hardware VA-API or NVENC is available with
`--gpu auto`, and VP8/VP9 via libvpx remain selectable. Zync never silently
falls back between encoders.

Keyboard and mouse input travels back through the RemoteDesktop portal, and PAM
checks your normal Linux account password.

There is nothing to install on the client device. Open one URL, sign in, and the
desktop is there in the tab. The real session keeps running on the Linux machine;
the browser is just a window into it.

<br>
<br>

![Zync streaming a GNOME Wayland desktop to a browser tab](./docs/resources/screenshot-1.png)

## Features

- **Small build:** a ReleaseSmall build is about 0.7 MB and links the desktop
  libraries already on your GNOME system.
- **GNOME Wayland capture** through the ScreenCast and RemoteDesktop portals.
- **H.264 via OpenH264 by default** at 60 fps on the CPU; the browser decodes
  with WebCodecs. OpenH264 uses about 30–50 MB at 1080p with low CPU overhead.
- **Optional direct hardware H.264:** `--video h264 --gpu auto` uses VA-API on
  Intel/AMD or NVENC on NVIDIA through direct APIs (no FFmpeg). There is no
  automatic fallback to OpenH264.
- **Optional libvpx modes:** `--video vp9` and `--video vp8`.
- **Keyboard and mouse control** with pointer coalescing and a release shortcut
  (`Ctrl+Alt+Shift`).
- **HTTPS by default** on port `7731`, with an mkcert certificate and PAM login.
- **Tray icon, notification, and systemd user service.** The Debian package starts
  Zync at graphical login.
- **Fixed buffers and bounded queues** for steady streaming memory.

## Video option matrix

Pick the encoder path that fits the machine:

| Option | Best for | Notes |
| --- | --- | --- |
| `zync` / `--video h264 --gpu cpu` (default) | **Most machines** | OpenH264 software H.264 (BSD-2-Clause). At 1080p it uses ~30–50 MB and encodes a frame in ~5 ms on a 6-core desktop CPU. |
| `--video h264 --gpu auto` | Systems with **good integrated graphics** (modern Intel/AMD VA-API, or NVIDIA NVENC) | Direct hardware H.264; lowest CPU and process-memory footprint. Fails if no GPU encoder is available. |
| `--video vp9` | Higher compression with CPU and memory headroom | ~175–195 MB libvpx working set at 1080p. |
| `--video vp8` | Low-memory libvpx option without H.264 | ~60–80 MB libvpx working set at 1080p. |
| `--video tiles` | Experimental bitmap updates | Changed 256×256 JPEG tiles; requires a `libturbojpeg` build. |

```bash
# Default: OpenH264 software H.264
./zig-out/bin/zync

# Hardware H.264 (direct VA-API or dynamically loaded NVENC)
./zig-out/bin/zync --video h264 --gpu auto

# Higher-compression libvpx VP9
./zig-out/bin/zync --video vp9
```

## Requirements

### Desktop machine

- Linux with `GNOME` on `Wayland`.
- `xdg-desktop-portal`, `xdg-desktop-portal-gnome`, and PipeWire running in the
  logged-in session.
- `gnome-shell-extension-appindicator` if you want the tray icon on stock `GNOME`.
- A session where you can approve the GNOME screen-sharing dialog once.

### Build tools

- [Zig 0.17.0](https://ziglang.org/download/0.17.0/) on `PATH`. Check with `zig version`.
- Development libraries for PipeWire, SPA, PAM, OpenSSL, OpenH264, libvpx, and libva (for VA-API).

Install them on Debian or Ubuntu:

```bash
sudo apt-get update
sudo apt-get install -y \
  libpipewire-0.3-dev libspa-0.2-dev \
  libpam0g-dev libssl-dev libvpx-dev libopenh264-dev libva-dev \
  libturbojpeg0-dev
```

`libopenh264` enables the default CPU H.264 path. `libvpx` enables the optional
VP9 and VP8 paths. `libva` enables direct VA-API hardware H.264 on Intel/AMD;
NVENC is loaded dynamically from the NVIDIA driver at runtime with no build-time
NVIDIA library. `libturbojpeg` enables experimental tile mode.

Missing optional libraries use Zig stub backends; the default OpenH264 path
requires `libopenh264-dev` at build time. x264 and FFmpeg are no longer linked;
the dormant x264 wrapper is never called and no x264 stub is compiled.

Normal installs under `/usr` need no extra variables. If the libraries live in a
custom prefix, set `ZYNC_PIPEWIRE_INCLUDE`, `ZYNC_SPA_INCLUDE`,
`ZYNC_DEV_LIB_DIR`, `ZYNC_VPX_INCLUDE`, `ZYNC_OPENH264_INCLUDE`,
`ZYNC_OPENH264_LIB_DIR`, `ZYNC_VAAPI_INCLUDE`, `ZYNC_VAAPI_LIB_DIR`, or `ZYNC_TURBOJPEG_INCLUDE`
for the build. These affect only the build, not the running server.

### Client device

- A browser with WebSocket and WebCodecs support. Chromium-based browsers work best.
- The mkcert root CA imported once, so the browser trusts the HTTPS certificate.

You need `mkcert` on the Linux desktop to create the certificate. Bun is optional
and only builds the documentation site.

## Quick start

Run these steps on the Linux desktop that owns the GNOME session.

### 1. Create the HTTPS certificate

Replace `192.168.1.50` with your desktop's LAN address.

```bash
mkdir -p ~/.config/zync
mkcert -install
mkcert \
  -cert-file ~/.config/zync/zync.pem \
  -key-file ~/.config/zync/zync-key.pem \
  192.168.1.50 localhost 127.0.0.1
```

Import `rootCA.pem` from `mkcert -CAROOT` into the browser or operating system on
each client device. Without the root CA, the browser rejects the certificate.

### 2. Build Zync

```bash
zig build -Doptimize=ReleaseFast --summary all
```

Confirm that `zig-out/bin/zync` exists. To install a prebuilt package instead,
see [Install from a release](#install-from-a-release).

### 3. Start the server

Run Zync from a terminal inside the logged-in GNOME session, then approve the
GNOME sharing dialog when it appears:

```bash
./zig-out/bin/zync
```

Zync listens on `0.0.0.0:7731` over HTTPS. The first start asks for screen-sharing
approval. Later starts reuse the saved restore token.

Do not start Zync from a root shell or from an SSH session without the graphical
session. It needs the session D-Bus and the portal.

### 4. Open it in a browser

1. Open `https://<LAN-IP>:7731` on the client device.
2. Sign in with your Linux account password.
3. Wait for the desktop to appear.
4. Click the streamed canvas to capture keyboard and mouse input.
5. Press `Ctrl+Alt+Shift` to release input.

The viewer shows the live FPS badge. Use **Log out** to end the browser session.

## Install from a release

GitHub Releases provide prebuilt Debian packages for **amd64** and **arm64**,
built with the default configuration (OpenH264 H.264 video, systemd user service, default
port 7731). The installer detects your architecture, downloads the matching
`.deb`, verifies its SHA-256 checksum, installs it with apt/dpkg, and reloads
the user service:

```bash
curl -fsSL https://im-ng.github.io/zync/install.sh | sh
```

From a checkout or after downloading the release installer:

```bash
docs/public/install.sh
docs/public/install.sh --version v0.1.0
docs/public/install.sh --dry-run
```

The installer requires `curl` and `sha256sum`, plus `apt-get` or `dpkg` with
sudo. The package declares its desktop runtime dependencies; install them
through your distribution's repositories. See [Operations](docs/operations.md)
for service setup and [SECURITY.md](SECURITY.md) for checksum and attestation
verification.

## Install with scripts or a package

### Source install script

On Debian or Ubuntu, `scripts/install.sh` installs the system libraries, installs
Zig 0.17.0 if it is missing, builds Zync, installs the binary, icon, and user
service, and enables the service:

```bash
scripts/install.sh
scripts/install.sh --deps-only
scripts/install.sh --prefix "$HOME/.local/bin"
```

The default install prefix is `~/.local/bin`. Create the mkcert certificate in
`~/.config/zync` before starting the service.

### Build a local Debian package

Build and install the package for the current architecture:

```bash
scripts/build-deb.sh
sudo apt install "./dist/zync_0.1.0-1_$(dpkg --print-architecture).deb"
```

The release workflow builds both `amd64` and `arm64` packages on GitHub runners
from the same scripts.

The package installs `/usr/bin/zync`, the tray icon, and the systemd user service
at `/usr/lib/systemd/user/zync.service`, enabled globally through
`/etc/systemd/user/graphical-session.target.wants/zync.service`.

`gnome-shell-extension-appindicator` is recommended for the tray icon. Without it,
the server and startup notification still work.

After installing, log out and back in, or start the service in the current
session:

```bash
systemctl --user daemon-reload
systemctl --user start zync.service
systemctl --user status zync.service
journalctl --user -u zync.service -f
```

The tray menu has **Open in browser**, the current URL, and **Quit Zync**. A
desktop notification shows the server URL when Zync starts.

Remove the package with `sudo apt remove zync`. That stops user services, reloads systemd, and removes the package-owned files, global enable symlink, unit, icon, and `zync-remove` helper.

To delete every remaining Zync reference — including `~/.config/zync` (certificate, key, and portal restore token), per-user systemd units, and anything left by a manual install — run:

```bash
sudo zync-remove
# or, from a checkout:
sudo scripts/remove.sh
```

Use `scripts/remove.sh --dry-run` to preview the paths first. It also works after a manual `scripts/install.sh` install.

### Run from a checkout

For a quick default development run, `scripts/dev-default.sh` builds the
Debug binary and starts Zync with its default settings (OpenH264 H.264, port 7731):

```bash
scripts/dev-default.sh
scripts/dev-default.sh --debug
scripts/dev-default.sh --listen 127.0.0.1 --insecure-http
```

`scripts/run-local.sh` builds in `ReleaseFast` instead and starts the binary.
Extra arguments are passed to Zync:

```bash
scripts/run-local.sh
scripts/run-local.sh --listen 127.0.0.1 --insecure-http
scripts/run-local.sh -- --debug
```

> [!WARNING]
> Never use `--insecure-http` on a LAN address. Plain HTTP is only for local
> development on loopback.

### Run at login without the package

After creating the certificate:

```bash
mkdir -p ~/.config/systemd/user
./zig-out/bin/zync systemd-unit > ~/.config/systemd/user/zync.service
systemctl --user daemon-reload
systemctl --user enable --now zync
```

Follow the log with `journalctl --user -u zync -f`.

## Commands

| Command                   | Purpose                                                    |
| ------------------------- | ---------------------------------------------------------- |
| `zync` or `zync run`      | Start the HTTPS server on port `7731`.                     |
| `zync probe [--out FILE]` | Open the portal and save one captured frame as a PPM.      |
| `zync auth check`         | Check a password from stdin through PAM.                   |
| `zync doctor`             | Check the session, D-Bus, PipeWire, certificate, and port. |
| `zync systemd-unit`       | Print the systemd user unit.                               |
| `zync --help`             | Show flags and subcommands.                                |
| `zync --version`          | Print the version.                                         |

See [API](docs/api.md) for all flags, environment variables, and frame formats.

## Development and verification

Run these from the repository root:

```bash
zig fmt --check build.zig build.zig.zon src examples
zig build
zig build test
zig build test -Doptimize=ReleaseSafe
bun install --frozen-lockfile
bun run docs:build
```

The checks mirror CI. Documentation lives in [`docs/README.md`](docs/README.md).

For daily troubleshooting:

- Run `zync doctor` to check the session environment.
- Add `--debug` or `ZYNC_DEBUG=1` to see `cap_fps`, `enc fps`, and sender timing.
- Check the active encoder in the startup log: `cpu (openh264)` by default, `vaapi (gpu)` / `nvenc (gpu)` for direct hardware H.264, or `vp9 (libvpx)` / `vp8 (libvpx)` with `--video vp9` / `--video vp8`.

## Security and limits

- Zync is for a trusted LAN. Keep HTTPS enabled; anyone who can sign in gets full
  control of the unlocked desktop.
- Keep the private key and the mkcert root CA private.
- Use `--insecure-http` only on loopback during development.
- Lock-screen capture remains unavailable from a user session. The GDM login screen is experimental via `scripts/setup-prelogin.sh`; see [Experimental](docs/experimental.md#pre-login-access).
- Adaptive bitrate, metadata cursor overlay, resume sharing, audio, clipboard,
  multi-monitor, EIS input, and WebRTC are not implemented yet.

See [Limitations](docs/limitations.md) for the full list and [Decisions](docs/decisions.md) for the design rationale.

## Documentation

- [Guide](docs/guide.md) - setup and first login.
- [API](docs/api.md) - commands, flags, endpoints, and frame formats.
- [Experimental: Zync Hub, WireGuard, and Pre-login](docs/experimental.md) - DVUI control panel, WireGuard quick start, and GDM pre-login capture.
- [Architecture](docs/architecture.md) - threads, capture pipeline, and streaming path.
- [Operations](docs/operations.md) - services, tray, troubleshooting, and security.
- [Decisions](docs/decisions.md) - why the pieces work this way.
- [Limitations](docs/limitations.md) - current gaps and scope.
- [Testing on VMs](docs/testing-vms.md) - Ubuntu, Fedora, Omarchy Linux, Debian, Mint, and Arch checks.
- [macOS](docs/macos.md) - browser client support and native server plan.
- [Roadmap](docs/roadmap.md) - current priorities and next steps.
- [Contributing](CONTRIBUTING.md) - verification gates and contribution rules.
- [Security](SECURITY.md) - vulnerability reporting and release verification.
- [Third-party notices](THIRD_PARTY_NOTICES.md) - third-party components, licenses, and distribution notices.

## License

Zync's own source is Apache-2.0; see [LICENSE](LICENSE). The vendored NVIDIA
`nvEncodeAPI.h` header is MIT-licensed. Compiled binaries dynamically link
system codec and desktop libraries (OpenH264 BSD-2, libvpx/libturbojpeg BSD-3,
libva/libdrm MIT, OpenSSL Apache-2.0, PipeWire, PAM, glibc); NVENC is loaded
dynamically from the installed NVIDIA driver. No GPL codec libraries are
linked: x264 and FFmpeg have been removed and the dormant x264 wrapper is
never called. See [Third-party notices](THIRD_PARTY_NOTICES.md) for what is in the
source tree versus each binary/package distribution, the required notices, and
full license texts. H.264 patent licensing is separate from copyright
licensing.
