<p align="center">
  <img src="./docs/resources/zync.png" alt="Zync logo" width="128" height="128">
</p>

<h1 align="center">zync</h1>

<p align="center"><strong>A lightweight remote desktop server in Zig</strong></p>

<p align="center">
  <a href="https://github.com/im-ng/zync/actions/workflows/ci.yml"><img src="https://github.com/im-ng/zync/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="#quick-start"><img src="https://img.shields.io/badge/Linux-supported-brightgreen" alt="Linux supported"></a>
  <a href="docs/macos.md"><img src="https://img.shields.io/badge/macOS-experimental-orange" alt="macOS experimental backend"></a>
  <a href="https://securityscorecards.dev/viewer/?uri=github.com/im-ng/zync"><img src="https://api.securityscorecards.dev/projects/github.com/im-ng/zync/badge" alt="OpenSSF Scorecard"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-Apache--2.0-blue.svg" alt="License: Apache-2.0"></a>
</p>

Zync streams a logged-in desktop to any browser on your LAN over HTTPS. The
primary target is GNOME Wayland on Linux; an experimental native macOS backend
uses ScreenCaptureKit, VideoToolbox, CGEvent, and OpenDirectory. On Linux one
small Zig binary captures through GNOME portals and PipeWire, encodes H.264
with OpenH264 by default, decodes in the tab with WebCodecs, and sends keyboard
and mouse input back. There is nothing to install on the client.

![Zync streaming a GNOME Wayland desktop to a browser tab](./docs/resources/screenshot-1.png)

## Features

- **Capture:** ScreenCast + RemoteDesktop portal session with a saved restore token.
- **Video:** OpenH264 CPU H.264 by default; opt-in direct VA-API/NVENC hardware; optional VP8/VP9 and experimental JPEG tiles. No automatic encoder fallback.
- **Input:** keyboard, pointer, buttons, wheel, and a `Ctrl+Alt+Shift` input-release shortcut.
- **Clipboard:** explicit two-way text sync in the viewer (**Paste to remote** / **Copy from remote**), 32 KiB limit; macOS uses `NSPasteboard`, Linux uses `wl-clipboard`.
- **Security:** HTTPS on port `7731` with mkcert and PAM login. Plain HTTP is loopback-only for development.
- **Desktop integration:** tray icon, startup notification, systemd user service, and Debian package.
- **Experimental:** native macOS backend (ScreenCaptureKit capture, asynchronous VideoToolbox H.264, CGEvent input, OpenDirectory login; requires macOS permissions), `zync-hub` control panel, WireGuard setup, and GDM pre-login access ([Experimental](docs/experimental.md), [macOS](docs/macos.md)).
- **macOS DMG (local testing only):** `scripts/build-macos-dmg.sh` builds an ad-hoc `Zync.app`/`dist/Zync-<version>.dmg` for local testing; official macOS distribution is deferred until Apple Developer Program signing/notarization is available.

## Release and distribution status

- **0.2.0 is the current release line:** Linux Debian `.deb` packages
  (amd64/arm64), `install.sh`, SBOM, checksums, and attestations, plus the
  experimental native macOS backend.
- **Official macOS binary distribution is deferred.** The native backend is
  experimental and remains source-build first. We will not claim or own official
  macOS binary distribution until an Apple Developer Program account provides
  Developer ID signing and notarization. Any ad-hoc DMG is for local testing
  only; the release workflow keeps unsigned/ad-hoc DMGs as workflow artifacts
  and attaches a DMG to public GitHub Releases only when Apple signing and
  notarization secrets are configured.
- **What comes next:** macOS input refinements, launchd Login Item,
  permission/certificate onboarding, and signed/notarized macOS distribution
  once the Apple Developer account is available.

## Video modes

| Mode | Use |
| --- | --- |
| `--video h264 --gpu cpu` (default) | OpenH264 software H.264, ~30–50 MB at 1080p |
| `--video h264 --gpu auto` | Direct VA-API (Intel/AMD) or NVENC (NVIDIA); fails if unavailable |
| `--video vp9` / `--video vp8` | Optional libvpx CPU modes; VP8 uses less memory |
| `--video tiles` | Experimental 256×256 JPEG tiles; needs `libturbojpeg` at build time |

## Quick start

On the Linux desktop, with Zig 0.17.0 and `mkcert` installed:

```bash
sudo apt-get install -y \
  libpipewire-0.3-dev libspa-0.2-dev libpam0g-dev libssl-dev \
  libvpx-dev libopenh264-dev libva-dev libturbojpeg0-dev \
  wl-clipboard

mkdir -p ~/.config/zync
mkcert -install
mkcert -cert-file ~/.config/zync/zync.pem \
       -key-file ~/.config/zync/zync-key.pem \
       192.168.1.50 localhost 127.0.0.1
# Replace 192.168.1.50 with your LAN address; import rootCA.pem on clients.

zig build -Doptimize=ReleaseFast
./zig-out/bin/zync
```

Run Zync inside the logged-in GNOME session (not root or SSH), approve the
GNOME sharing dialog once, then open `https://<LAN-IP>:7731` and sign in with
your Linux account password.

### macOS (experimental)

Requires macOS 14+, Xcode Command Line Tools, Zig 0.17.0, OpenSSL 3/4
(`brew install openssl@3` or `openssl@4`), and `mkcert`. Build and check
permissions:

```bash
zig build -Doptimize=ReleaseSafe
./zig-out/bin/zync doctor
./zig-out/bin/zync --listen 127.0.0.1 --port 7789 --insecure-http
```

Open `http://127.0.0.1:7789/` and sign in with your macOS account password.
Screen Recording and input-control permission are required: on macOS 27.3+
input is granted under **Privacy & Security → System & App Protection
Override** (Override System Protections); earlier versions use Accessibility.
Use the mkcert certificate flow above for LAN HTTPS. The experimental backend
always uses VideoToolbox H.264. The app bundle runs as a menu-bar item
(Open/Copy URL/Quit) and can be built locally with
`./scripts/build-macos-dmg.sh`; it is ad-hoc signed and **not an official
distribution**. launchd and onboarding are not implemented yet. See
[macOS](docs/macos.md).

## Install as a package

```bash
curl -fsSL https://zync.zerolabz.in/install.sh | sh
```

Or build and install locally:

```bash
scripts/build-deb.sh
sudo apt install "./dist/zync_0.2.0-1_$(dpkg --print-architecture).deb"
systemctl --user start zync.service
```

The Debian package installs `/usr/bin/zync`, the tray icon, the systemd user
service, and `/usr/bin/zync-remove`. On a fresh home directory, create the mkcert
certificate in `~/.config/zync` first (see Quick start); the package does not
generate TLS keys, and `zync.service` reports `NoCertificate` without `zync.pem`
and `zync-key.pem`. For pre-login access after logout/reboot, run
`sudo zync-prelogin-setup` once to create the separate pre-login passkey and
enable the trigger (see [Experimental](docs/experimental.md#pre-login-access)).
Remove all remaining user files with `sudo zync-remove` (or
`sudo scripts/remove.sh`). For source installs, run `scripts/install.sh`.

## Commands

| Command | Purpose |
| --- | --- |
| `zync` | Start the HTTPS server on port `7731`. |
| `zync probe [--out FILE]` | Capture one portal frame as a PPM. |
| `zync auth check` | Check a password through PAM (Linux) or OpenDirectory (macOS). |
| `zync doctor` | Check platform permissions/services, certificate, and port. |
| `zync systemd-unit` | Print the Linux systemd user unit. |
| `zync --help` / `--version` | Help and version. |

`probe`, `systemd-unit`, and `prelogin-*` are Linux-only. `zync-spike` on macOS
keeps the focused ScreenCaptureKit/VideoToolbox/CGEvent/OpenDirectory test
commands.

See [API](docs/api.md) for flags, environment variables, and endpoints.

## Development

```bash
zig fmt --check build.zig build-common.zig build-linux.zig build-macos.zig build.zig.zon src
zig build
zig build test
zig build test -Doptimize=ReleaseSafe
bun install --frozen-lockfile && bun run docs:build
```

## Documentation

- [Guide](docs/guide.md) — setup and package details
- [API](docs/api.md) — commands, flags, endpoints, frame formats
- [Experimental](docs/experimental.md) — Zync Hub, WireGuard, GDM pre-login
- [Operations](docs/operations.md) — services, diagnostics, security
- [Architecture](docs/architecture.md) — threads and data flow
- [Decisions](docs/decisions.md) — rationale and trade-offs
- [Limitations](docs/limitations.md) — gaps and video library licenses
- [Roadmap](docs/roadmap.md) — status and next steps
- [Testing on VMs](docs/testing-vms.md) — QEMU matrix and distro blockers
- [macOS](docs/macos.md) — browser client and experimental native server backend
- [Release notes](docs/release-notes/index.md) — v0.2.0 macOS and v0.1.0 Linux
- [Contributing](CONTRIBUTING.md) and [Security](SECURITY.md)

## Security and license

Use Zync only on a trusted LAN or WireGuard network; anyone who signs in gets
control of the unlocked desktop. Keep the private key and mkcert root CA private.
See [Limitations](docs/limitations.md) for the full scope.

Zync's source is Apache-2.0 (see [LICENSE](LICENSE)). It links only permissive
or system runtime libraries: OpenH264 (BSD-2), libvpx/libturbojpeg (BSD-3),
libva/libdrm (MIT), OpenSSL (Apache-2.0), PipeWire, PAM, glibc, and macOS system
frameworks (ScreenCaptureKit, VideoToolbox, CoreMedia, CoreVideo, CoreGraphics,
ApplicationServices, OpenDirectory). NVENC loads the NVIDIA driver at runtime
using a vendored MIT header. x264 and FFmpeg have been removed. See
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) and
[docs/licenses.md](docs/licenses.md) for details.
