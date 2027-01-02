---
title: Zync
description: "Zync: mental model, setup guide, CLI and API reference, architecture, design decisions, limitations, operations, and roadmap."
---

# Zync

Zync is a single Zig binary for a desktop: GNOME Wayland on Linux, or the experimental native macOS backend. On Linux it captures the screen through GNOME portals and PipeWire, streams H.264 over HTTPS to a browser, and sends keyboard and mouse input back through the RemoteDesktop portal. OpenH264 CPU encoding is the default; direct VA-API/NVENC hardware, VP8/VP9, and experimental JPEG tiles are opt-in. Zync never falls back between encoders. The macOS backend uses ScreenCaptureKit capture, asynchronous VideoToolbox H.264, CGEvent input, and OpenDirectory login.

```mermaid
flowchart LR
    portal[GNOME portals] -->|dmabuf frames| pw[PipeWire]
    pw --> cap[Capture] --> slot[Frame slot] --> enc[Encoder]
    enc --> ring[Encoded ring] --> server[zync :7731]
    browser[Browser] -->|login + WebSocket| server
    server -->|input events| portal
```

## What it does

- **Platforms:** Linux GNOME Wayland and an experimental native macOS backend.
- **Capture:** Linux uses a ScreenCast + RemoteDesktop portal session with a saved restore token (`~/.config/zync/restore-token`); macOS uses ScreenCaptureKit.
- **Video:** Linux defaults to OpenH264 H.264 (`--gpu cpu`) with opt-in direct VA-API/NVENC, optional VP9/VP8, and experimental JPEG tiles; macOS encodes with asynchronous VideoToolbox H.264.
- **Input:** keyboard, pointer, buttons, wheel, and pointer coalescing; RemoteDesktop portal on Linux, CGEvent on macOS; `Ctrl+Alt+Shift` releases input.
- **Clipboard:** explicit two-way text sync through viewer buttons (32 KiB limit, no images/files or background push); macOS uses `NSPasteboard`, Linux uses `wl-clipboard` where available.
- **Service:** HTTPS on `0.0.0.0:7731`; Linux has a tray icon, startup notification, systemd user service, and Debian package; macOS has a menu-bar app item and a local/test DMG builder.
- **Experimental:** native macOS backend, `zync-hub`, WireGuard guidance, and GDM pre-login access. See [Experimental](./experimental.md) and [macOS](./macos.md).

## Release status

- **0.2.0 is the current release line:** Linux Debian `.deb` packages
  (amd64/arm64), `install.sh`, SBOM, checksums, and attestations, plus the
  experimental native macOS backend.
- **Official macOS binary distribution is deferred.** The native backend is
  experimental and source-build first. We will not claim or own official macOS
  binary distribution until an Apple Developer Program account provides
  Developer ID signing and notarization. Local DMG builds are ad-hoc and for
  testing only; unsigned/ad-hoc DMGs stay workflow artifacts and are attached
  to public releases only when signed and notarized.

## Limits

Linux: GNOME Wayland only (no X11, KDE, or Sway); one graphical GNOME session at a time for pre-login; no lock-screen capture, WebRTC, adaptive bitrate, audio, multi-monitor, or EIS input. Debian/Ubuntu is the reference distribution; other distros still have gaps. Experimental macOS: Screen Recording and input-control permissions are required (on macOS 27.3+ via System & App Protection Override); no signed/notarized public binary distribution until the Apple Developer account exists; no launchd agent or onboarding yet; macOS uses VideoToolbox H.264 only. Clipboard sync is manual text-only (32 KiB) and Linux requires `wl-clipboard` where the Wayland session permits clipboard access. See [Limitations](./limitations.md).

## Documentation

- [Guide](./guide.md) — setup, package install, and video modes.
- [API](./api.md) — commands, flags, endpoints, and frame formats.
- [Experimental](./experimental.md) — Hub, WireGuard, and pre-login access.
- [Operations](./operations.md) — running at login, diagnostics, and security.
- [Architecture](./architecture.md) — threads and data flow.
- [Decisions](./decisions.md) — rationale and trade-offs.
- [Limitations](./limitations.md) — current gaps and licenses.
- [Testing on VMs](./testing-vms.md) — QEMU matrix and cross-distro blockers.
- [macOS](./macos.md) — browser client notes and experimental native server backend.
- [Release notes](./release-notes/index.md) — v0.2.0 macOS and v0.1.0 Linux.
- [Roadmap](./roadmap.md) — status and next steps.
- [Third-party notices](./licenses.md) — components, licenses, and distribution notices.
