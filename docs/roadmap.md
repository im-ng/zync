---
title: Roadmap
description: "Zync status and next steps."
---

# Roadmap

Current behavior lives in the [Zync Documentation](./start.md).

## Current mode

- Default: OpenH264 CPU H.264 (`--video h264 --gpu cpu`); hardware H.264 is opt-in (`--gpu auto`, `vaapi`, `nvenc`) with no fallback. Optional VP8/VP9 and experimental JPEG tiles. x264 and FFmpeg are removed.
- Capture: GNOME ScreenCast + RemoteDesktop portals and PipeWire; GNOME 48.7 benefits from the optional Mutter frame-limiter backport. Experimental GDM pre-login uses the direct Mutter backend with a virtual 1920×1080 output.
- Experimental native macOS backend on `main`: ScreenCaptureKit capture, asynchronous VideoToolbox H.264, CGEvent input, OpenDirectory login, OpenSSL TLS, and a menu-bar app item. Official macOS binary distribution waits for an Apple Developer Program account for Developer ID signing/notarization; launchd and onboarding remain future work.
- Service: systemd user unit at graphical login, tray icon, startup notification, Debian package, and `zync-remove`.
- Clipboard: explicit **Paste to remote** / **Copy from remote** text sync (32 KiB cap); macOS uses `NSPasteboard`, Linux uses `wl-clipboard` where available; no background push or non-text formats.
- Memory: fixed buffers and bounded queues, ~40 MiB fixed at 1080p plus ~30–50 MiB encoder; paused and released when no viewer is connected.
- Hardening: exclusive port bind, 32 connection/session cap, TLS/idle timeouts, joinable threads, cancellable portal waits, clean shutdown. CI verifies Linux builds/tests and macOS shared-core tests/release builds.

## Shipped stages

| Stage | Result | Status |
| --- | --- | --- |
| 0–3 | CLI, portal probes, PAM login, WebSocket test picture, HTTPS | ✅ |
| 4–5 | H.264/OpenH264 default, direct VA-API/NVENC options, input coalescing | ✅ |
| 6 | Doctor, systemd unit, clean shutdown, logout, tray, notification, `.deb` | ✅ |
| 7 | WebRTC transport | Planned |
| macOS | Native backend (ScreenCaptureKit, VideoToolbox, CGEvent, OpenDirectory), menu-bar app, local DMG builder | Experimental |
| Extra | `zync-hub` control panel, WireGuard helper, experimental GDM pre-login | Experimental |

## Next steps

| Priority | Task |
| --- | --- |
| P1 | Fix macOS input gaps (secondary/right-click, held-key auto-repeat), add permission/certificate onboarding, and support a launchd Login Item. |
| P1 | Validate direct NVENC on real NVIDIA hardware/driver. |
| P2 | Add end-to-end coverage for delayed portal approval, TLS close/fragmentation, WebSocket stress, injector overflow, tray D-Bus, and package install. |
| P2 | Profile idle wakeups and tune condition-wait timeouts/diagnostics. |

## Deferred

WebRTC, adaptive bitrate, metadata cursor overlay, resume after portal close, audio, automatic clipboard push and non-text clipboard formats, multi-monitor, EIS/touch, KMS/DRM capture, cross-distro packaging beyond Debian/Ubuntu, RPM/Flatpak/AppImage, official macOS binary distribution (Developer ID signing/notarization; deferred until an Apple Developer Program account is available), GPG signing, and H.264 patent-licensing strategy. Lock screen remains unavailable; GDM login screen is experimental on Debian 13 / GNOME 48.
