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
portals and PipeWire, and streams H.264 video over HTTPS to a browser on your LAN.
VA-API and NVENC handle encoding when available, with x264 as the CPU fallback.

Keyboard and mouse input travels back through the RemoteDesktop portal, and PAM
checks your normal Linux account password.

There is nothing to install on the client device. Open one URL, sign in, and the
desktop is there in the tab. The real session keeps running on the Linux machine;
the browser is just a window into it.

<br>
<br>

![Zync streaming a GNOME Wayland desktop to a browser tab](./docs/resources/screenshot-1.png)

## Features

- **Small build:** the stripped ReleaseFast binary is under 1 MB (about 693 KB)
  and links the desktop libraries already on your GNOME system.
- **GNOME Wayland capture** through the ScreenCast and RemoteDesktop portals.
- **H.264 video** at 60 fps, using VA-API or NVENC when available and x264 as the
  CPU fallback. The browser decodes with WebCodecs.
- **Keyboard and mouse control** with pointer coalescing and a release shortcut
  (`Ctrl+Alt+Shift`).
- **HTTPS by default** on port `7731`, with an mkcert certificate and PAM login.
- **Tray icon, notification, and systemd user service.** The Debian package starts
  Zync at graphical login.
- **Fixed buffers and bounded queues** for steady streaming memory.

## Requirements

### Desktop machine

- Linux with `GNOME` on `Wayland`.
- `xdg-desktop-portal`, `xdg-desktop-portal-gnome`, and PipeWire running in the
  logged-in session.
- `gnome-shell-extension-appindicator` if you want the tray icon on stock `GNOME`.
- A session where you can approve the GNOME screen-sharing dialog once.

### Build tools

- [Zig 0.17.0](https://ziglang.org/download/0.17.0/) on `PATH`. Check with `zig version`.
- Development libraries for PipeWire, SPA, PAM, OpenSSL, and x264.

Install them on Debian or Ubuntu:

```bash
sudo apt-get update
sudo apt-get install -y \
  libpipewire-0.3-dev libspa-0.2-dev \
  libpam0g-dev libssl-dev libx264-dev \
  libavcodec-dev libavutil-dev \
  libswscale-dev libva-dev \
  libturbojpeg0-dev
```

The FFmpeg and VA-API libraries enable the GPU H.264 path.

`libturbojpeg` enables experimental tile mode.

Without them, Zync still builds with the CPU x264 encoder and stub backends.

Normal installs under `/usr` need no extra variables. If the libraries live in a
custom prefix, set `ZYNC_PIPEWIRE_INCLUDE`, `ZYNC_SPA_INCLUDE`,
`ZYNC_DEV_LIB_DIR`, `ZYNC_X264_INCLUDE`, `ZYNC_FFMPEG_INCLUDE`, or
`ZYNC_TURBOJPEG_INCLUDE` for the build. These affect only the build, not the
running server.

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
zig build --release=small --summary all
```

`ReleaseFast` is the recommended build for normal use. Confirm that
`zig-out/bin/zync` exists.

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

## Install with scripts or a package

### Install script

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

### Debian package

Build and install the package:

```bash
scripts/build-deb.sh
sudo apt install ./dist/zync_0.1.0-1_amd64.deb
```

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

Remove the package with `sudo apt remove zync`.

### Run from a checkout

`scripts/run-local.sh` builds in `ReleaseFast` and starts the binary. Extra
arguments are passed to Zync:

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
- Check the active encoder in the startup log: `vaapi (gpu)`, `nvenc (gpu)`, or `cpu (x264)`.

## Security and limits

- Zync is for a trusted LAN. Keep HTTPS enabled; anyone who can sign in gets full
  control of the unlocked desktop.
- Keep the private key and the mkcert root CA private.
- Use `--insecure-http` only on loopback during development.
- Lock-screen and login-screen capture are impossible from a user session.
- Adaptive bitrate, metadata cursor overlay, resume sharing, audio, clipboard,
  multi-monitor, EIS input, and WebRTC are not implemented yet.

See [Limitations](docs/limitations.md) for the full list and [Decisions](docs/decisions.md) for the design rationale.

## Documentation

- [Guide](docs/guide.md) - setup and first login.
- [API](docs/api.md) - commands, flags, endpoints, and frame formats.
- [Architecture](docs/architecture.md) - threads, capture pipeline, and streaming path.
- [Operations](docs/operations.md) - services, tray, troubleshooting, and security.
- [Decisions](docs/decisions.md) - why the pieces work this way.
- [Limitations](docs/limitations.md) - current gaps and scope.
- [Testing on VMs](docs/testing-vms.md) - Debian, Ubuntu, Mint, and Arch checks.
- [macOS](docs/macos.md) - browser client support and native server plan.
- [Roadmap](docs/roadmap.md) - current priorities and next steps.

## License

Apache-2.0. See [LICENSE](LICENSE).
