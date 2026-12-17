---
title: Roadmap
description: "Zync roadmap and current status: stage-by-stage progress from capture and H.264 streaming to packaging, WebRTC transport, and future work."
---

# Zync — Roadmap

> [!NOTE]
> Current behavior lives in the Zync Docs hub, [`start.md`](./start.md). The stage-by-stage history is in `plan.md` at the repository root. This page records status and next steps.

## Current mode

- **Default video:** `--video h264` with `--gpu auto`. On this desktop it selects `vaapi (gpu)`; x264 is the CPU fallback.
- **Tile mode:** experimental only (`--video tiles`, built with `libturbojpeg`). It is not the default, and the current package and service use GPU H.264.
- **Capture:** GNOME ScreenCast portal and PipeWire. GNOME 48.7's Mutter frame-limiter backport restores the 60 fps capture cadence.
- **Service:** systemd user unit started at graphical login by the Debian package, with a tray icon and startup notification.
- **Memory:** fixed buffers lowered to four PipeWire capture buffers and four encoded slots. On 1080p VA-API, RSS is about 120 MB after the first frames and stays flat.
- **Hardening:** active connections are capped at 32 with a 10-second TLS handshake deadline and a 30-second idle timeout. Capture, tray, and injector threads are joinable, portal/D-Bus waits cancel on shutdown, and startup failure paths unwind cleanly. Streaming waits use condition variables instead of 1–2 ms polling, and `--debug`/`ZYNC_DEBUG=1` opts into per-second diagnostics.

## Shipped

| Stage | Result | Status |
| ----- | ------ | ------ |
| 0 | CLI and build | ✅ |
| 1 | `zync probe` and `zync auth check` on the Linux desktop | ✅ |
| 2 | Login page, sessions, WebSocket, test picture | ✅ |
| 3 | HTTPS with mkcert | ✅ |
| 4 | Live H.264 picture with fixed buffers and GPU path | ✅ |
| 5 | Keyboard and mouse control with coalescing | ✅ |
| 6 | `zync doctor`, `zync systemd-unit`, graceful shutdown, logout, tray icon, notification, Debian package | 🚧 Partial — metadata cursor overlay and resume sharing remain |
| 7 | WebRTC transport | ⏳ Planned |
| Hardening | Joinable capture/tray/injector threads, cancellable portal waits, ordered startup cleanup, one `EncodedSlot` streaming path, 32-connection cap with TLS/idle timeouts, opt-in diagnostics, and condition waits | ✅ |

## Next best steps (personal use)

These come from the architecture review and target the personal LAN tool first.

| Priority | Step | Done when |
| -------- | ---- | --------- |
| P2 | Add end-to-end integration coverage for delayed portal approval + early shutdown, TLS fragmentation/close, WebSocket stress, injector overflow, tray D-Bus, and package install. | The suite covers these paths and runs in CI; unit tests already cover D-Bus wait cancellation, stream deadlines, and encoded-frame ordering/gaps. |
| P2 | Profile idle wakeups and tune the condition-wait timeouts and `--debug` diagnostics. | Idle CPU wakeups stay low while shutdown stays prompt. |

## Deferred / out of scope for personal use

Unless personal use changes, these stay out of scope for now:

- Metadata cursor overlay (`cursor_mode = 4`), resume-sharing after the portal closes, and a `zync doctor` tray check.
- Cross-distro packaging (Ubuntu, Arch, Mint), `/etc/pam.d/zync`, Arch library paths, and the QEMU VM matrix ([VM testing](./testing-vms.md)).
- Clean-machine Debian package verification and packaging CI.
- Tile mode productization, parallel tile encoding, and `SPA_META_VideoDamage`.
- macOS native server and the macOS browser verification matrix ([macOS](./macos.md)).
- WebRTC/TailRTC transport, adaptive bitrate, audio, multi-monitor, clipboard, EIS input, KMS/DRM capture, and lower-memory streaming profiles.
- Release licensing, package signing, checksums, and publishing workflows.

The lock screen and login screen remain unavailable to a user-session program.
