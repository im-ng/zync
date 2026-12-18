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
        slot[Double-buffered frame slot]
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
| Encoder | 1 | Colour conversion and H.264 encoding via OpenH264 by default (or direct VA-API/NVENC or libvpx VP9/VP8 when selected), or tile change detection and JPEG encoding. |
| Injector | 1 | D-Bus delivery of input events. |
| Tray | 1 | StatusNotifierItem and DBusMenu objects on the session bus, plus the startup notification. |

## Capture pipeline

- Zync asks GNOME for linear Dmabufs first (`modifier = 0`).
- If the portal returns Intel Y-tiled buffers, `src/c/zync_pw.c` uses the CPU Y-tile de-tiler as a fallback.
- Each Dmabuf is mapped once while viewers are connected. When the last browser disconnects, the PipeWire stream is paused and its dmabuf mappings, de-tile scratch buffer, packed capture-slot buffers, I420/encoder output buffers, and the codec/library context are released; they are recreated on demand for the next viewer.
- `Slot` holds two fixed frame buffers. Capture writes a free buffer while the encoder reads the newest buffer; if both buffers are busy, that capture is dropped instead of blocking PipeWire or overwriting a reader. There is no per-frame allocation.
- The encoder writes output into a fixed buffer and publishes into a four-entry `EncodedSlot` ring; each slot is sized from `--max-bitrate` with a 1 MiB floor. The portal stream requests two PipeWire buffers to keep 1080p Dmabuf mappings to about 16 MiB.
- Each browser sender keeps its own sequence cursor. Encoded video frames are sent in order; a backlog overflow asks for a fresh keyframe. Tile packets are self-contained.

## Video paths

- **H.264 (default, `--video h264`):** OpenH264 software encoding is the default (`--gpu cpu`), with the CPU converter producing I420 and the encoder sending AVCC NALs for WebCodecs (`format = 0`). It uses ~30–50 MiB at 1080p. Direct hardware encoding is opt-in: `--gpu vaapi` drives Intel/AMD VA-API through libva/libva-drm; `--gpu nvenc` dynamically loads the NVIDIA driver's NVENC interface; `--gpu auto` tries VA-API then NVENC and fails if neither is usable. Within each backend, 4-thread BGRA→NV12 conversion feeds the encoder. Nothing falls back between OpenH264 and hardware. x264 and FFmpeg have been removed; the dormant x264 wrapper is never called.
- **VP9 (optional, `--video vp9`):** converts frames to I420 and encodes them on the CPU with libvpx, sending raw VP9 chunks for WebCodecs (`format = 3`). It needs no GPU and never falls back to H.264. libvpx's VP9 internals allocate ~120 MiB at 1080p init and ~175–195 MiB while encoding.
- **VP8 (optional, `--video vp8`):** the same I420 path through libvpx's VP8 encoder, sending raw VP8 chunks (`format = 4`); uses ~60–80 MiB at 1080p.
- **Tiles (experimental, `--video tiles`):** 256×256 tiles are compared against the previous frame; changed tiles are JPEG-encoded with libturbojpeg and sent as one binary packet (`format = 2`). The browser decodes each tile with `createImageBitmap` and draws it on the canvas.
- Encoder pacing encodes every newly captured frame, capped at `--fps` from the frame start. The portal request uses at least 60 fps.
- Zync does not implement a video codec in-tree. H.264 encoding is performed by OpenH264 (CPU) or direct VA-API/NVENC (hardware), VP9/VP8 encoding by libvpx, and tile encoding by libturbojpeg; those libraries' licenses apply to compiled distributions. See [Video encoding and library licenses](./limitations.md#video-encoding-and-library-licenses).

## Input path

Browser events enter a fixed 256-entry injector ring. Pending pointer motion is coalesced to the newest position; keyboard and button events stay ordered. The browser also coalesces motion to one update per animation frame and flushes it before clicks or wheel events.

## Tray, notification, and startup

- On server start, `src/desktop/tray.zig` connects to the session bus, claims `org.kde.StatusNotifierItem-<pid>-1`, and exports `/StatusNotifierItem` and `/MenuBar`.
- The item is a standard StatusNotifierItem with `IconName`, `Menu`, `Status`, and `XAyatanaLabel` properties. The menu implements the minimal `com.canonical.dbusmenu` methods used by `gnome-shell-extension-appindicator`: open in browser, show URL, and quit.
- Zync registers with `org.kde.StatusNotifierWatcher` and also sends one `org.freedesktop.Notifications` notification with the LAN URL.
- The Debian package installs the user unit at `/usr/lib/systemd/user/zync.service` and enables it globally through `/etc/systemd/user/graphical-session.target.wants/zync.service`.

## Browser client

- Video frames (H.264 by default, with VP9/VP8 selectable) are decoded with WebCodecs and presented on `requestAnimationFrame`; only the newest pending frame is drawn. If the decode queue exceeds 8 frames, the client resets its decoder and requests a fresh keyframe over the WebSocket (`{"type":"keyframe"}`). Tile updates keep at most 2 queued packets and request a full-tile refresh when they fall behind.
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
| `src/video/` | Frame slots, conversion, Zig VP8/VP9 libvpx wrappers, Zig tile wrapper, Zig hardware dispatcher and optional-library stubs, OpenH264 wrapper, dormant x264 wrapper, pacing. |
| `src/input/` | Key map, fixed input ring, portal injection. |
| `src/c/` | Only the remaining low-level C/C++ bridges: PipeWire capture (`zync_pw.c`), the OpenH264 C++ shim (`zync_openh264.cpp`), direct VA-API (`zync_vaapi.c`), and dynamically loaded NVENC (`zync_nvenc.c` with vendored MIT `nvEncodeAPI.h`). |
| `src/cimport/` | Tiny header-only inputs for build-time `translate-c` bindings to system libvpx and libturbojpeg headers; no third-party code is vendored. |
| `src/web/` | Login, viewer, styles, logo, browser client. |
| `scripts/` | Dependency/source installer, release installer, local dev runner, removal helper, Debian package builder, SBOM generator, docs sync. |
| `packaging/` | systemd user unit, Debian package metadata, and maintainer scripts. |
| `.github/` | Pinned-SHA CI, release, SBOM, and Scorecard workflows; release checklist and repository metadata. |

## Architecture decisions

| Decision | Why | Consequence / status |
| -------- | --- | -------------------- |
| Ship one executable with internal module seams (`net/`, `desktop/`, `auth/`, `video/`, `input/`, `web/`) and no public library API. | Zync is a desktop service; one binary installs and runs. | Modules stay internal; tests enter through `src/root.zig`. No ABI promise. |
| Use one thread per browser connection plus dedicated capture, encoder, injector, and tray threads instead of an async runtime. | A few LAN viewers do not need an event loop; blocking OpenSSL, PipeWire, D-Bus, and VA-API/NVENC work stays isolated. | Active connections are capped at 32. TLS handshakes time out after 10 seconds and idle connections close after 30 seconds. |
| Stream through fixed buffers: double-buffered `Slot` → encoder → four-entry `EncodedSlot` ring, with a 256-entry input ring. | Avoids per-frame heap allocation, keeps fixed memory low, and isolates slow browsers. | Backpressure is explicit: stale frames drop and senders wait for a fresh keyframe. Adaptive bitrate is not implemented. |
| Default to H.264 via OpenH264 (`--video h264 --gpu cpu`); direct VA-API/NVENC hardware is opt-in with `--gpu auto`/`vaapi`/`nvenc`; VP9/VP8 remain optional libvpx modes; remove x264 and FFmpeg and compile optional support with Zig stubs. | The default path is permissive, fast enough for 60 fps 1080p, and uses ~30–50 MiB. No GPL runtime libraries are linked and no silent fallback occurs between encoders. | Multiple encoder paths; the remaining C/C++ boundary is PipeWire, the OpenH264 C++ shim, and the VA-API/NVENC shims. NVENC needs runtime validation on NVIDIA hardware. |
| Keep codec glue in Zig and translate system libvpx/libturbojpeg headers at build time; keep only ABI-heavy low-level shims in C/C++. | Zig 0.17 removed `@cImport`, and the VP8/VP9, tile, dispatcher, and stub logic doesn't need C. | Done; `src/c/` holds only PipeWire, OpenH264 C++, VA-API, and NVENC shims. |
| Terminate HTTPS with OpenSSL memory BIOs and a per-connection mutex. | Zig 0.17.0 has no TLS server, and OpenSSL is already on the Linux desktop. | Reader and sender share one SSL object; concurrency and close behavior are subtle and must stay isolated and stress-tested. |
| Share one combined RemoteDesktop + ScreenCast portal session and publish late-bound capture state through atomic registries. | Input and screen belong to one permission grant, and browsers may connect before the portal dialog is approved. | Capture, tray, and injector threads are joinable; portal waits cancel on shutdown; `startDesktop` failure paths unwind ownership in reverse order. |
| Authenticate with PAM (`cockpit` service), random in-memory session cookies, and per-address failure delays. | Reuses the Linux account password without storing a second credential. | Sessions do not survive restart, one user/session owns the server, and distro PAM service naming remains a portability gap. |
| Send H.264 by default (OpenH264; direct hardware opt-in) over an HTTPS WebSocket and decode with WebCodecs; keep VP9/VP8, raw test frames, and experimental JPEG tiles as alternatives. | Simple browser client, no plugin, and a permissive default codec path. | LAN-only; no WebRTC, NAT traversal, or cloud relay. Tile mode is experimental and needs `libturbojpeg`. |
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
- Lock-screen and login-screen access are out of scope for the normal portal user-session path. The experimental GDM pre-login path uses a separate direct Mutter backend.
- Adaptive bitrate, metadata cursor overlay, audio, multi-monitor, clipboard, EIS input, and WebRTC are not implemented.
- The lock-screen limit and exact known-bug status are tracked in [Decisions](./decisions.md).

## See also

- [Decisions](./decisions.md) — why each architectural choice was made.
- [Guide](./guide.md) — setup.
- [Operations](./operations.md) — verification and running.
- [Testing on VMs](./testing-vms.md) — cross-distro test matrix.
- [macOS](./macos.md) — platform boundaries and native server plan.
