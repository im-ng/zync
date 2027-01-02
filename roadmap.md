# Zync — Roadmap

User-facing documentation lives in [`docs/`](docs/README.md). Current behavior is in `docs/`; this page tracks status and next steps.

## Current

- **Video:** OpenH264 CPU H.264 is default (`--video h264 --gpu cpu`); hardware H.264 is opt-in (`--gpu auto|vaapi|nvenc`) with no fallback. Optional libvpx VP8/VP9 and experimental JPEG tiles; x264/FFmpeg removed.
- **Capture:** GNOME portal + PipeWire; optional GNOME 48.7 Mutter frame-limiter backport. Experimental GDM pre-login uses direct Mutter capture with a virtual 1920×1080 output and MemFd buffers. Experimental macOS backend on `main` uses ScreenCaptureKit + asynchronous VideoToolbox + CGEvent + OpenDirectory with a menu-bar app item (launchd/onboarding deferred).
- **Service:** systemd user unit at graphical login, tray icon, startup notification, `.deb`, and `zync-remove`.
- **Clipboard:** explicit **Paste to remote** / **Copy from remote** text sync (32 KiB); macOS `NSPasteboard`, Linux `wl-clipboard`.
- **Limits:** one graphical GNOME session at a time; no lock-screen capture, WebRTC, adaptive bitrate, audio, multi-monitor, or EIS input. Debian/Ubuntu is the reference distribution.

## Next steps

1. Validate direct NVENC on real NVIDIA hardware/driver.
2. Add end-to-end coverage for delayed portal approval, TLS close/fragmentation, WebSocket stress, injector overflow, tray D-Bus, and package install.
3. Profile idle wakeups and tune condition-wait timeouts/diagnostics.

## Deferred

WebRTC, adaptive bitrate, metadata cursor, resume sharing, audio, automatic clipboard push and non-text clipboard formats, multi-monitor, EIS/touch, KMS/DRM capture, cross-distro packaging beyond Debian/Ubuntu, RPM/Flatpak/AppImage, official macOS binary distribution (Developer ID signing/notarization, launchd, onboarding; deferred until an Apple Developer Program account is available), GPG signing, and H.264 patent licensing strategy.

The lock screen is unavailable. GDM login screen is experimental on Debian 13 / GNOME 48 via `scripts/setup-prelogin.sh`.
