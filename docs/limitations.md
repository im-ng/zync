---
title: Limitations
description: "Zync limitations: GNOME Wayland only, no X11 or lock-screen capture, trusted-LAN scope, and missing audio, clipboard, multi-monitor, and WebRTC support."
---

# Limitations

Zync works on a logged-in GNOME Wayland desktop and targets a trusted LAN. This page lists what the current implementation does not support, the known bugs, and the packaging gaps so you can plan around them.

> [!NOTE]
> Current behavior lives in the [Zync Documentation](./start.md). This page summarizes the boundaries; [Decisions](./decisions.md) explains why each one was chosen.

## Platform and session

| Area | Current limitation |
| ---- | ------------------ |
| Desktop | Linux with GNOME on Wayland only. X11, KDE Plasma, Sway, and other compositors are not supported. |
| Required services | Needs `xdg-desktop-portal`, `xdg-desktop-portal-gnome`, and a running PipeWire session. Missing portals stop capture or input. |
| Lock and login screens | A user-session program cannot capture or unlock the lock screen or login screen. |
| Server operating system | Linux only. macOS works as a browser client; a native macOS server is not implemented. See [macOS](./macos.md). |
| Multiple sessions | One `zync` process serves one logged-in user session. There is no user switching or session chooser in the browser. |
| Multiple monitors | Multi-monitor viewing is not implemented. Zync streams the first source returned by the portal. |
| First-run approval | The first portal session shows a GNOME sharing dialog. Zync saves a restore token in `~/.config/zync/restore-token` and reuses it, but falls back to a fresh dialog if GNOME rejects the token. |
| Distribution support | Debian 13 GNOME Wayland is the reference target. Ubuntu, Mint, and Arch still have cross-distro gaps: the PAM service is fixed to `cockpit`, `build.zig` assumes Debian multiarch paths, the `.deb` is host-specific, Mint supports only its GNOME session, and tray extension package names differ. See [Testing on VMs](./testing-vms.md). |
| Mutter frame limiter | GNOME 48.7's Mutter delivers roughly 30–45 fps with uneven gaps at a 60 fps request. The backported patch in `scripts/mutter/` helps, but activating the per-user `libmutter` override requires logging out and back in because Wayland GNOME Shell cannot restart in place. GNOME 51.2 and newer have the upstream fix. See [Operations](./operations.md#mutter-487-frame-limiter-patch). |

## Video, browser, and input

| Area | Current limitation |
| ---- | ------------------ |
| Transport | H.264 over an HTTPS WebSocket, decoded with WebCodecs. WebRTC is not implemented, so there is no cloud relay, NAT traversal, or TURN support. Zync is LAN-only. |
| Adaptive bitrate | Not implemented. `--max-bitrate` is a ceiling only; the encoder does not adjust quality from connection telemetry. |
| Cursor overlay | Metadata cursor support (`cursor_mode = 4`) is not implemented. The cursor stays embedded in the captured picture. |
| Resume sharing | Not implemented. The viewer's **Resume sharing** button is disabled; if the portal session closes, restart Zync. |
| Audio and clipboard | Audio streaming and clipboard sharing are not implemented. |
| Multi-monitor | Viewing or selecting between multiple displays is not implemented. |
| Input devices | Keyboard, pointer, buttons, wheel, and drag work through the RemoteDesktop portal. EIS/touch input is not implemented. |
| Tile mode | `--video tiles` is experimental. It sends changed 256×256 JPEG tiles, requires `libturbojpeg` development files at build time, inherits the same portal capture cadence, and is not the default. The packaged service uses GPU H.264. |
| GPU encoders | VA-API is verified on Intel UHD 630; the NVENC path is present but less exercised in the documented verification. Without FFmpeg development libraries, Zync builds a CPU-only stub and falls back to x264. |
| Browser support | The H.264 path needs WebCodecs. Browsers without it fall back to the raw debug frame format. Browser-reserved shortcuts such as `Cmd+W` and `Cmd+R` cannot always be captured by the page. |
| Input release | `Ctrl+Alt+Shift` releases input to the browser, and window blur releases held keys. There is no separate keyboard-only capture mode. |

## Security and deployment

| Area | Current limitation |
| ---- | ------------------ |
| Network scope | Built for a trusted LAN. There is no built-in public-internet exposure, reverse-proxy auth, or relay. |
| Certificate trust | HTTPS needs an mkcert certificate and the mkcert root CA imported on every client. Zync warns when the certificate expires within 14 days but does not renew it automatically. |
| Plain HTTP | Allowed only on loopback with `--insecure-http` for development. It must not be used on a LAN address. |
| Authentication | Login checks the Linux account password through PAM. There is no two-factor authentication, account picker, or per-user role separation; anyone who signs in controls the unlocked desktop. |
| Sessions | Sessions are capped at 32 concurrent entries, expire after 30 minutes idle or 12 hours total, and failed logins are delayed per address. There is no persistent audit log. |
| Connections | Active connections are capped at 32; TLS handshakes time out after 10 seconds and idle connections close after 30 seconds. |
| Tray icon | Stock GNOME does not show StatusNotifierItem icons without `gnome-shell-extension-appindicator`. Without it, the server and startup notification still work, but there is no tray menu. |
| Licensing | Zync is Apache-2.0, but x264 and Debian's FFmpeg build are GPL-linked system libraries. Distributing compiled binaries needs a licensing decision before release. |

## Packaging, diagnostics, and tests

| Area | Current limitation |
| ---- | ------------------ |
| Packaging | Only a host-specific Debian package is produced by `scripts/build-deb.sh`. There is no RPM, Flatpak, AppImage, ARM package, package signing, or automated release workflow yet. |
| `zync doctor` | Checks the session type, session bus, PipeWire, portal version, and certificate. It does not check the tray service yet. |
| Default logs | Per-second `zync-diag` and `cap_cb` diagnostics are off by default. Enable them with `--debug` or `ZYNC_DEBUG=1` when investigating capture or encoder timing. |
| Test coverage | CI covers formatting, unit tests, and the docs build. Unit tests cover D-Bus wait cancellation, stream deadlines, and encoded-frame ordering/gaps. End-to-end coverage for delayed portal approval, early shutdown, TLS fragmentation/close, WebSocket stress, injector overflow, tray D-Bus, and package install is still missing, and there is no coverage or benchmark job yet. |
| Clean-machine verification | The Debian package still needs a clean GNOME install check and CI verification. |
| Tablet / VM smoothness | Software-rendered VMs are suitable for functional checks, not 60 fps or GPU CPU-usage measurements. Use bare metal or GPU passthrough for performance checks. See [Testing on VMs](./testing-vms.md). |

## Not implemented yet

The following items are planned or under consideration and should not be expected in the current build:

- WebRTC/TailRTC transport as an opt-in alternative to HTTPS WebSockets.
- Metadata cursor overlay and resuming a closed portal sharing session.
- Adaptive bitrate control.
- Audio streaming, multi-monitor viewing, clipboard sharing, and EIS/touch input.
- A native macOS server backend.
- RPM, Flatpak, AppImage, and signed release artifacts.
- Cross-distro packaging and a `/etc/pam.d/zync` PAM service.

See [Roadmap](./roadmap.md) for the current priorities and [Decisions](./decisions.md) for the rationale behind each limit.

## See also

- [Zync Documentation](./start.md) — the hub and mental model.
- [Guide](./guide.md) — setup and first login.
- [Operations](./operations.md) — packages, services, and troubleshooting.
- [Architecture](./architecture.md) — modules, threads, and data flow.
- [Decisions](./decisions.md) — design choices and alternatives.
- [Testing on VMs](./testing-vms.md) — QEMU test matrix and cross-distro blockers.
- [macOS](./macos.md) — browser client support and native server plan.
- [Roadmap](./roadmap.md) — next steps and later work.
