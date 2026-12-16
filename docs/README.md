# Zync

Zync is a binary, not a library. The Linux machine keeps running GNOME. Zync asks GNOME's portals for a screen stream, encodes it as H.264 (GPU VA-API/NVENC when available, x264 fallback), and sends it to the browser over an HTTPS WebSocket.

The browser sends keyboard and mouse events back. The default mode is H.264 with GPU encoding; changed-tile JPEG mode is an experimental alternative.

The binary also registers a tray icon, sends a startup notification, and can run as a systemd user service started by the Debian package at graphical login.

```mermaid
flowchart LR
    portal[GNOME portals] -->|dmabuf frames| pw[PipeWire]
    pw --> cap[Capture thread]
    cap --> slot[Triple-buffered slot]
    slot --> enc[Encoder]
    enc --> ring[Fixed encoded ring]
    ring --> server[zync on port 7731]
    browser[Browser] -->|login and WebSocket| server
    server -->|input events| portal
```

> [!IMPORTANT]
> The browser is a thin client. No Linux emulator runs in the tab; the real desktop stays on the Linux machine.

## Key decisions

| Area              | Current decision                                                                                                                                                                     |
| ----------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Platform          | One Zig 0.17.0 binary for a logged-in GNOME Wayland session; no X11 or lock-screen capture.                                                                                          |
| Network           | HTTPS on port `7731` by default; OpenSSL; plain HTTP only on loopback for development.                                                                                               |
| Login             | PAM (`cockpit` service), session cookies, failure delays, POST `/logout`.                                                                                                            |
| Permissions       | Combined RemoteDesktop + ScreenCast portal session; restore token saved in `~/.config/zync/restore-token`.                                                                           |
| Capture           | Linear Dmabuf first; Y-tiled CPU fallback; fixed triple-buffered slot; cached mappings.                                                                                              |
| Video             | H.264 over WebSocket with WebCodecs; GPU VA-API/NVENC when present, x264 otherwise; default 60 fps.                                                                                  |
| Tile mode         | Experimental `--video tiles` sends changed 256×256 JPEG tiles. It requires a build with `libturbojpeg` development files and is not the default; the current service uses GPU H.264. |
| Memory            | Fixed frame pools and bounded queues; no per-frame heap allocation.                                                                                                                  |
| Input             | RemoteDesktop portal; fixed injector ring; client and server pointer coalescing.                                                                                                     |
| Service awareness | StatusNotifierItem tray icon with open/quit menu, startup notification, systemd user service, and Debian package.                                                                    |

The full rationale and trade-offs live in [Decisions](./decisions.md).

## Platform support

| Platform                        | Role   | Status                                                                                              |
| ------------------------------- | ------ | --------------------------------------------------------------------------------------------------- |
| Debian and Ubuntu GNOME Wayland | Server | Supported. Build the package on the target release.                                                 |
| Arch Linux GNOME Wayland        | Server | Planned. The VM matrix and cross-distro fixes are documented in [Testing on VMs](./testing-vms.md). |
| Linux Mint                      | Server | Only a GNOME session is supported. Cinnamon, MATE, and XFCE are not supported.                      |
| Browser on macOS                | Client | Supported; test Chrome, Firefox, and Safari.                                                        |
| macOS                           | Server | Not supported. See [macOS](./macos.md) for the native backend plan.                                 |

## Glossary

| Term             | Meaning                                                                                                   |
| ---------------- | --------------------------------------------------------------------------------------------------------- |
| **Portal**       | GNOME's permission service. It grants screen capture and input after user approval.                       |
| **PipeWire**     | The media service that delivers screen frames after the portal grants them.                               |
| **Capture slot** | A fixed triple buffer that lets capture and encoding exchange frames without copying.                     |
| **Encoded ring** | Fixed slots that queue encoded frames for browser senders.                                                |
| **WebCodecs**    | The browser API that decodes H.264 frames in the default path.                                            |
| **Tile mode**    | Experimental changed-rectangle JPEG updates, enabled with `--video tiles` when built with `libturbojpeg`. |
| **PAM**          | The Linux password system Zync uses to check the login password.                                          |
| **mkcert**       | The tool that issues the HTTPS certificate Zync loads at startup.                                         |

## Stages

| Stage | Result                                                                                                 | Status                                                         |
| ----- | ------------------------------------------------------------------------------------------------------ | -------------------------------------------------------------- |
| 0     | CLI and build                                                                                          | ✅                                                             |
| 1     | `zync probe` and `zync auth check` on the Linux desktop                                                | ✅                                                             |
| 2     | Login page, sessions, WebSocket, test picture                                                          | ✅                                                             |
| 3     | HTTPS with mkcert                                                                                      | ✅                                                             |
| 4     | Live H.264 picture with fixed buffers and GPU path                                                     | ✅                                                             |
| 5     | Keyboard and mouse control with coalescing                                                             | ✅                                                             |
| 6     | `zync doctor`, `zync systemd-unit`, graceful shutdown, logout, tray icon, notification, Debian package | ✅  |
| 7     | WebRTC transport                                                                                       | ⏳ Planned                                                     |

See [`roadmap.md`](./roadmap.md) for the next prioritized steps.

## See also

- [Decisions](./decisions.md) — key decisions, rationale, and known limits.
- [Limitations](./limitations.md) — what the current implementation does not support.
- [Guide](./guide.md) — setup from a fresh checkout.
- [API](./api.md) — commands, flags, and environment variables.
- [Operations](./operations.md) — verification and daily running.
- [Testing on VMs](./testing-vms.md) — QEMU matrix for Debian, Ubuntu, Mint, and Arch.
- [macOS](./macos.md) — browser client support and the native server plan.
- [Architecture](./architecture.md) — the parts, threads, and data flow.
- [Roadmap](./roadmap.md) — current status and next best steps.
