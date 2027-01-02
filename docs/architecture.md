---
title: Architecture
description: "How Zync works: Linux portals/PipeWire and macOS ScreenCaptureKit/VideoToolbox pipelines, fixed buffers, encoder threads, WebSocket streaming, and input injection."
---

# Architecture

On Linux, Zync runs inside a logged-in GNOME session, captures through GNOME portals and PipeWire, encodes video, and streams it to a browser over HTTPS. The experimental pre-login path uses Mutter's direct RemoteDesktop/ScreenCast APIs instead of user portals.

On macOS, the shared server selects `src/macos/backend.zig`: ScreenCaptureKit feeds the same `Slot`, asynchronous VideoToolbox callbacks encode into the same `EncodedSlot`, CGEvent injects input, and OpenDirectory verifies the local account password. Transport, WebSocket framing, browser assets, and the WebCodecs client are shared.

```mermaid
flowchart LR
    portal[GNOME portals] -->|dmabuf/memfd frames| pw[PipeWire]
    pw --> cap[Capture thread] --> slot[Double frame slot]
    slot --> enc[Encoder thread] --> ring[Encoded ring]
    ring --> zync[zync :7731]
    browser[Browser] -->|WebSocket input| zync
    zync -->|events| injector[Injector thread] --> portal
    zync -->|PAM / pre-login check| auth[Auth]
```

## Threads

| Thread | Role |
| --- | --- |
| Main | Listener polling, connection acceptance, coordinated shutdown |
| Per browser | TLS/WebSocket I/O and frame sender |
| Capture | PipeWire stream loop and frame publishing |
| Encoder | Colour conversion + H.264/VP8/VP9 or JPEG tile encoding |
| Injector | Ordered input delivery: D-Bus on Linux, CGEvent on macOS |
| Tray | StatusNotifierItem, menu, startup notification |
| Handoff | Greeter-only watcher that logs out the old greeter after GDM handoff |

## Capture pipeline

- Portal sessions request linear DMA-BUF frames; Intel Y-tiled buffers are de-tiled on the CPU (`src/c/zync_pw.c`).
- Direct pre-login sessions request MemFd buffers so remote sessions without GPU device access still work; the virtual output is created at the configured size (`1920x1080` default).
- `Slot` holds two fixed frame buffers; captures drop instead of blocking if both are busy. Transient frames that do not match the fixed encoder size are ignored.
- Encoder output goes into a four-entry `EncodedSlot` ring sized from `--max-bitrate` (1 MiB floor). Senders keep their own sequence cursor and request a fresh keyframe if they fall behind.
- When the last viewer disconnects, capture pauses and PipeWire mappings, frame buffers, conversion buffers, and codec context are released. The next viewer recreates them.

## Video and input paths

- **H.264 (default):** OpenH264 software encoding (`--gpu cpu`) converts BGRA to I420 and sends AVCC NALs (`format = 0`). Direct hardware options are `--gpu vaapi` (libva) or `--gpu nvenc` (runtime-loaded NVIDIA driver), with `--gpu auto` trying VA-API then NVENC; no software fallback.
- **VP8/VP9:** optional libvpx CPU paths (`format = 4` / `format = 3`).
- **Tiles:** experimental 256×256 JPEG tile deltas via libturbojpeg (`format = 2`).
- **Input:** browser events enter a 256-entry ring; motion is coalesced, keyboard/buttons stay ordered. The portal injector sends RemoteDesktop D-Bus events; direct pre-login uses Mutter's direct input methods.
- **Clipboard:** explicit JSON `clipboard` control messages are handled by the WebSocket session outside the input ring; `src/clipboard.zig` reads/writes `NSPasteboard` on macOS or `wl-paste`/`wl-copy` on Linux with a 32 KiB text cap.

## Browser and lifecycle

- WebCodecs decodes H.264/VP8/VP9 and draws the newest frame on `requestAnimationFrame`. Backlog overflow resets the decoder and requests a keyframe; tile backlog requests a full refresh.
- Pages/assets are embedded in the binary with `Cache-Control: no-store`. `/logout` clears the session cookie.
- `Ctrl+C`/`SIGTERM`/`SIGHUP` stop listeners, wake/join connections, stop capture/encode/input, close the portal session, and release port `7731` exclusively.
- In remote pre-login sessions, `/usr/libexec/zync-service-check` makes systemd skip the portal user service; direct pre-login owns port `7731`. Local desktop sessions keep `zync.service`.

## Source map

| Path | Role |
| --- | --- |
| `src/main.zig`, `cli.zig`, `config.zig` | Entry point, flags/env, defaults/validation |
| `src/net/` | TLS, HTTP, WebSocket, connection lifecycle |
| `src/auth/` | PAM, PBKDF2 pre-login credential, session cookies |
| `src/desktop/` | D-Bus codec/client, portal, restore token, Mutter direct backend, handoff, PipeWire wrapper, tray; `backend.zig` selects Linux or macOS |
| `src/auth/` | PAM/OpenDirectory backend (`backend.zig`), PBKDF2 pre-login credential, session cookies |
| `src/macos/` | macOS spike, keymap, doctor, and ScreenCaptureKit/VideoToolbox/CGEvent/OpenDirectory Zig wrappers |
| `src/video/` | Frame slots, conversion, OpenH264/VA-API/NVENC/libvpx/tile wrappers, pacing |
| `src/clipboard.zig` | Cross-platform text clipboard read/write (`NSPasteboard`, `wl-clipboard`) |
| `src/input/` | Keymap, injector ring, portal/direct input |
| `src/c/` | PipeWire capture, OpenH264 C++ shim, direct VA-API/NVENC shims; `src/c/macos/` Objective-C shims |
| `src/web/` | Mode-aware login page, viewer, CSS, browser client |
| `packaging/`, `scripts/` | systemd units, pre-login hooks/setup, Debian package, install/remove helpers, docs sync |

## See also

- [Decisions](./decisions.md) — rationale and trade-offs
- [Limitations](./limitations.md) — gaps and licenses
- [Operations](./operations.md) — verification and running
- [Experimental](./experimental.md) — pre-login direct backend and Hub
