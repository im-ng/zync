# Architecture

Zync is a binary that runs inside a logged-in GNOME session. It reads the screen through GNOME's portals, encodes or tiles the picture, and sends it to a browser over HTTPS.

## What / Why

Wayland does not let a normal program read the screen or inject input. The permission portals are the supported route. PipeWire delivers frames, and the RemoteDesktop portal receives input.

```mermaid
flowchart LR
    subgraph linux[Linux machine, GNOME session]
        portal[xdg-desktop-portal]
        pw[PipeWire stream]
        cap[Capture thread]
        slot[Triple-buffered frame slot]
        enc[Encoder thread]
        ring[Fixed encoded-frame ring]
        zync[zync on port 7731]
        dbus[D-Bus client]
        injector[Injector thread]
        pam[PAM]
    end
    browser[Browser on the LAN]
    portal -->|dmabuf frames| pw --> cap --> slot --> enc --> ring --> zync
    browser -->|keyboard and mouse| zync
    zync -->|input events| injector --> dbus --> portal
    browser -->|HTTPS and WebSocket| zync
    zync -->|password check| pam
```

## Threads

| Thread | Count | Owns |
| ------ | ----- | ---- |
| Main | 1 | Listener polling, connection acceptance, and coordinated shutdown. |
| Connection | 1 per browser | One socket, its TLS state, WebSocket reader, and one frame sender. |
| Capture | 1 | The PipeWire stream loop and Dmabuf publishing. |
| Encoder | 1 | Colour conversion and H.264 encoding, or tile change detection and JPEG encoding. |
| Injector | 1 | D-Bus delivery of input events. |
| Tray | 1 | StatusNotifierItem and DBusMenu objects on the session bus, plus the startup notification. |

## Capture pipeline

- Zync asks GNOME for linear Dmabufs first (`modifier = 0`).
- If the portal returns Intel Y-tiled buffers, `src/c/zync_pw.c` uses the CPU Y-tile de-tiler as a fallback.
- Each Dmabuf is mapped once and kept mapped until the stream stops.
- `Slot` holds three fixed frame buffers. Capture writes a free buffer while the encoder reads the newest buffer, so there is no per-frame frame copy or allocator work.
- The encoder writes output into a fixed buffer and publishes into a four-entry `EncodedSlot` ring sized from `--max-bitrate`. The portal stream requests four PipeWire buffers instead of eight to keep Dmabuf mappings low.
- Each browser sender keeps its own sequence cursor. H.264 deltas are sent in order; a backlog overflow asks for a fresh IDR. Tile packets are self-contained.

## Video paths

- **H.264 (default):** GPU mode chooses VA-API on Intel/AMD, NVENC on NVIDIA, or falls back to x264. The FFmpeg path uses `async_depth = 1`, 4-thread `swscale` NV12 conversion, and writes AVCC NALs for WebCodecs. The x264 path uses CRF quality with a VBV ceiling.
- **Tiles (experimental, `--video tiles`):** 256×256 tiles are compared against the previous frame; changed tiles are JPEG-encoded with libturbojpeg and sent as one binary packet (`format = 2`). The browser decodes each tile with `createImageBitmap` and draws it on the canvas.
- Encoder pacing encodes every newly captured frame, capped at `--fps` from the frame start. The portal request uses at least 60 fps.

## Input path

Browser events enter a fixed 256-entry injector ring. Pending pointer motion is coalesced to the newest position; keyboard and button events stay ordered. The browser also coalesces motion to one update per animation frame and flushes it before clicks or wheel events.

## Tray, notification, and startup

- On server start, `src/desktop/tray.zig` connects to the session bus, claims `org.kde.StatusNotifierItem-<pid>-1`, and exports `/StatusNotifierItem` and `/MenuBar`.
- The item is a standard StatusNotifierItem with `IconName`, `Menu`, `Status`, and `XAyatanaLabel` properties. The menu implements the minimal `com.canonical.dbusmenu` methods used by `gnome-shell-extension-appindicator`: open in browser, show URL, and quit.
- Zync registers with `org.kde.StatusNotifierWatcher` and also sends one `org.freedesktop.Notifications` notification with the LAN URL.
- The Debian package installs the user unit at `/usr/lib/systemd/user/zync.service` and enables it globally through `/etc/systemd/user/graphical-session.target.wants/zync.service`.

## Browser client

- H.264 frames are decoded with WebCodecs and presented on `requestAnimationFrame`; only the newest pending frame is drawn. If the decode queue exceeds 8 frames, the client resets its decoder and requests a fresh IDR over the WebSocket (`{"type":"keyframe"}`). Tile updates keep at most 2 queued packets and request a full-tile refresh when they fall behind.
- The canvas uses `alpha: false` and `desynchronized: true`.
- The login and viewer pages share the dark glass design and Zync logo.
- `/logout` destroys the session and clears the cookie.

## Source map

| Path | Role |
| ---- | ---- |
| `src/main.zig` | Entry point and subcommand dispatch. |
| `src/cli.zig` | Flag and environment parsing. |
| `src/config.zig` | Defaults and validation. |
| `src/doctor.zig` | Environment checks and systemd unit text. |
| `src/net/` | HTTP, TLS, WebSocket, connection lifecycle. |
| `src/auth/` | PAM check, sessions, cookies, login throttling. |
| `src/desktop/` | D-Bus codec/client, portal session, restore token, PipeWire wrapper, tray item. |
| `src/video/` | Frame slots, conversion, x264, FFmpeg GPU wrapper, tile wrapper, pacing. |
| `src/input/` | Key map, fixed input ring, portal injection. |
| `src/c/` | PipeWire capture, x264 wrapper, FFmpeg GPU wrapper, tile JPEG wrapper and stubs. |
| `src/web/` | Login, viewer, styles, logo, browser client. |
| `scripts/` | Dependency installer, local runner, Debian package builder, docs sync. |
| `packaging/` | systemd user unit and Debian package metadata. |

## Architecture decisions

| Decision | Why | Consequence / status |
| -------- | --- | -------------------- |
| Ship one executable with internal module seams (`net/`, `desktop/`, `auth/`, `video/`, `input/`, `web/`) and no public library API. | Zync is a desktop service; one binary installs and runs. | Modules stay internal; tests enter through `src/root.zig`. No ABI promise. |
| Use one thread per browser connection plus dedicated capture, encoder, injector, and tray threads instead of an async runtime. | A few LAN viewers do not need an event loop; blocking OpenSSL, PipeWire, D-Bus, and FFmpeg work stays isolated. | Active connections are capped at 32. TLS handshakes time out after 10 seconds and idle connections close after 30 seconds. |
| Stream through fixed buffers: triple-buffered `Slot` → encoder → four-entry `EncodedSlot` ring, with a 256-entry input ring. | Avoids per-frame heap allocation, keeps RSS predictable, and isolates slow browsers. | Backpressure is explicit: stale frames drop and senders wait for a fresh keyframe. Adaptive bitrate is not implemented. |
| Prefer GPU H.264 (VA-API, then NVENC) and fall back to x264; compile FFmpeg and turbojpeg support optionally with stubs. | Runs on systems without GPU development libraries while using hardware when present. | Two encoder paths and manual C ownership boundaries; GPU, NVENC, and tile paths need targeted verification. |
| Terminate HTTPS with OpenSSL memory BIOs and a per-connection mutex. | Zig 0.17.0 has no TLS server, and OpenSSL is already on the Linux desktop. | Reader and sender share one SSL object; concurrency and close behavior are subtle and must stay isolated and stress-tested. |
| Share one combined RemoteDesktop + ScreenCast portal session and publish late-bound capture state through atomic registries. | Input and screen belong to one permission grant, and browsers may connect before the portal dialog is approved. | Capture, tray, and injector threads are joinable; portal waits cancel on shutdown; `startDesktop` failure paths unwind ownership in reverse order. |
| Authenticate with PAM (`cockpit` service), random in-memory session cookies, and per-address failure delays. | Reuses the Linux account password without storing a second credential. | Sessions do not survive restart, one user/session owns the server, and distro PAM service naming remains a portability gap. |
| Send H.264 over an HTTPS WebSocket and decode with WebCodecs; keep raw test frames and experimental JPEG tiles as alternatives. | Simple browser client, no plugin, and good LAN latency. | LAN-only; no WebRTC, NAT traversal, or cloud relay. Tile mode is experimental and needs `libturbojpeg`. |
| Scope the current architecture to personal, single-user LAN use. | Avoids the cost of packaging matrices, cloud transport, and native platform backends. | Cross-distro packaging, macOS server, WebRTC, release signing, and optional media features are deferred unless scope changes. |

## Next steps

Prioritized for personal use. The full list is in the [Roadmap](./roadmap.md).

| Priority | Step | Why |
| -------- | ---- | --- |
| P2 | Finish end-to-end integration coverage for delayed portal approval and early shutdown, TLS fragmentation/close, WebSocket stress, injector overflow, tray D-Bus, and package install. | Unit tests now cover D-Bus wait cancellation, stream deadlines, and encoded-frame ordering/gaps; the remaining concurrency and packaging paths need end-to-end coverage. |
| P2 | Profile idle wakeups and tune the condition-wait timeouts and `--debug` diagnostics. | Streaming waits on conditions instead of 1–2 ms polling; profiling should confirm the timeout bounds are low enough for shutdown and low-cost while idle. |

## Trade-offs and limits

- HTTPS is in the binary because Zig 0.17.0 has no TLS server; OpenSSL is linked as a system library.
- Connection admission is capped at 32 active connections. TLS handshakes have a 10-second deadline, and idle HTTP/WebSocket connections close after 30 seconds without inbound traffic.
- Per-second streaming diagnostics are off by default. Enable them with `--debug` or `ZYNC_DEBUG=1`.
- The portal is the supported Wayland capture route, but GNOME 48.7/Mutter has a known 60 fps limiter bug (fixed in GNOME 51.2). A backported patch is applied through a per-user `libmutter` override; it becomes active after the next login.
- Lock-screen and login-screen access are out of scope for a user-session program.
- Adaptive bitrate, metadata cursor overlay, audio, multi-monitor, clipboard, EIS input, and WebRTC are not implemented.
- The lock-screen limit and exact known-bug status are tracked in [Decisions](./decisions.md).

## See also

- [Decisions](./decisions.md) — why each architectural choice was made.
- [Guide](./guide.md) — setup.
- [Operations](./operations.md) — verification and running.
- [Testing on VMs](./testing-vms.md) — cross-distro test matrix.
- [macOS](./macos.md) — platform boundaries and native server plan.
