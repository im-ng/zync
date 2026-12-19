---
title: Zync
description: "Zync: mental model, setup guide, CLI and API reference, architecture, design decisions, limitations, operations, and roadmap."
---

# Zync

Zync is a single Zig binary for a GNOME Wayland desktop. It captures the screen through GNOME portals and PipeWire, streams H.264 over HTTPS to a browser, and sends keyboard and mouse input back through the RemoteDesktop portal. OpenH264 CPU encoding is the default; direct VA-API/NVENC hardware, VP8/VP9, and experimental JPEG tiles are opt-in. Zync never falls back between encoders.

```mermaid
flowchart LR
    portal[GNOME portals] -->|dmabuf frames| pw[PipeWire]
    pw --> cap[Capture] --> slot[Frame slot] --> enc[Encoder]
    enc --> ring[Encoded ring] --> server[zync :7731]
    browser[Browser] -->|login + WebSocket| server
    server -->|input events| portal
```

## What it does

- **Capture:** ScreenCast + RemoteDesktop portal session; saves a restore token in `~/.config/zync/restore-token`.
- **Video:** OpenH264 H.264 by default (`--gpu cpu`), opt-in direct VA-API/NVENC (`--gpu auto|vaapi|nvenc`), optional VP9/VP8, and experimental JPEG tiles.
- **Input:** keyboard, pointer, buttons, wheel, and pointer coalescing; `Ctrl+Alt+Shift` releases input.
- **Service:** HTTPS on `0.0.0.0:7731`, tray icon, startup notification, systemd user service, and Debian package.
- **Experimental:** `zync-hub`, WireGuard guidance, and GDM pre-login access. See [Experimental](./experimental.md).

## Limits

GNOME Wayland only (no X11, KDE, or Sway); one graphical GNOME session at a time for pre-login; no lock-screen capture, WebRTC, adaptive bitrate, audio, clipboard, multi-monitor, or EIS input. Debian/Ubuntu is the reference distribution; other distros still have gaps. See [Limitations](./limitations.md).

## Documentation

- [Guide](./guide.md) — setup, package install, and video modes.
- [API](./api.md) — commands, flags, endpoints, and frame formats.
- [Experimental](./experimental.md) — Hub, WireGuard, and pre-login access.
- [Operations](./operations.md) — running at login, diagnostics, and security.
- [Architecture](./architecture.md) — threads and data flow.
- [Decisions](./decisions.md) — rationale and trade-offs.
- [Limitations](./limitations.md) — current gaps and licenses.
- [Testing on VMs](./testing-vms.md) — QEMU matrix and cross-distro blockers.
- [macOS](./macos.md) — browser client notes and server plan.
- [Roadmap](./roadmap.md) — status and next steps.
- [Third-party notices](./licenses.md) — components, licenses, and distribution notices.
