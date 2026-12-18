---
title: Design Decisions
description: "Design decisions behind Zync: why one small Zig binary, GNOME Wayland portals, PipeWire, H.264 over WebSocket, PAM login, and fixed buffers."
---

# Decisions

This page records the main decisions behind Zync, why they were made, and their current status.

## Product and platform

| Decision | Reason | Status |
| -------- | ------ | ------ |
| Name the project **Zync** and ship one binary built with Zig 0.17.0. | The binary owns the server, protocols, and browser assets. There is no library API. | Done |
| Run inside the logged-in GNOME Wayland session. | Wayland blocks direct screen reads and input injection for normal programs. | Done |
| Use `xdg-desktop-portal` with the ScreenCast and RemoteDesktop interfaces. | Portals are the supported Wayland route for screen capture and input. | Done |
| Keep the lock screen out of scope; support the GDM login screen experimentally. | A user-session program cannot unlock a locked session. The remote GDM greeter has no physical monitor, so the experimental pre-login mode uses GDM's remote-display API and Mutter's direct RemoteDesktop/ScreenCast D-Bus interfaces with a virtual output. | Limit for lock screen; experimental pre-login in `scripts/setup-prelogin.sh` |
| Default to port **7731** and HTTPS with an mkcert certificate. | A predictable local port and a browser-trusted certificate avoid warnings. | Done |
| Allow plain HTTP only on loopback with `--insecure-http`. | The login password must not travel over the LAN unencrypted. | Done |
| Use PAM through the existing `cockpit` service for login. | Reuses the Linux account password without storing a second password. | Done |
| Use session cookies with failure delays and a logout endpoint. | Cookie is random, `HttpOnly`, `Secure`, and expires; failures slow guessing. | Done |

## Portal session and restore tokens

| Decision | Reason | Status |
| -------- | ------ | ------ |
| Keep one combined RemoteDesktop + ScreenCast session. | Input devices and screen streams belong to the same permission grant. | Done |
| Pass `persist_mode = 2` and `restore_token` **only** on `RemoteDesktop.SelectDevices`. | GNOME rejects persistence options on `ScreenCast.SelectSources` for a remote desktop session. | Done |
| Save the token in `~/.config/zync/restore-token`. | GNOME rotates the token on each accepted session; the latest token must be reused. | Done |
| Fall back to a fresh session if a saved token is rejected. | A stale or revoked token must not prevent startup. | Done |
| Send `Session.Close` on shutdown. | Without it GNOME can keep the sharing session alive after Zync exits. | Done |

## Capture and memory model

| Decision | Reason | Status |
| -------- | ------ | ------ |
| Ask for linear Dmabufs first (`modifier = 0`). | Removes a full-frame CPU Y-tile de-tile pass on GNOME 48. | Done |
| Keep the Intel Y-tiled de-tiler as a fallback. | Some systems or portal versions may still return tiled buffers. | Done |
| Cache each Dmabuf mapping for the stream lifetime. | Avoids `mmap`/`munmap` work on every frame. | Done |
| Use a double-buffered fixed `Slot` for captured frames. | Capture writes a free buffer while the encoder reads the newest one without copying or holding a long lock; drops a capture when both are busy. | Done |
| Use a fixed four-entry `EncodedSlot` ring sized from `--max-bitrate` with a 1 MiB floor. | Prevents per-frame heap allocation and absorbs about 67 ms of sender scheduling jitter at 60 fps without reserving a full second of bitrate per slot. | Done |
| Request two PipeWire capture buffers and map each once. | Each extra 1080p Dmabuf mapping costs about 8 MiB for the stream lifetime; two covers producer/consumer handoff because buffers are requeued promptly. | Done |
| Allocate sender and encoder buffers once and reuse them. | Keeps streaming memory flat and removes allocator timing spikes. | Done |
| Pause PipeWire capture and release frame/conversion buffers and the codec/library context when no browser is connected. | Idle service CPU stays near zero; idle memory drops by ~44 MB of frame buffers plus ~120 MB for libvpx VP9 (or the active hardware/tile context) at 1080p. | Done; the next viewer re-creates buffers and the encoder on demand. |
| Cap all queues: 4 encoded slots, 256 input events, 32 sessions, 256 failure entries. | Bounds memory use and gives explicit backpressure behavior. | Done |
| Keep portal capture instead of KMS/DRM as the default. | KMS capture can bypass Mutter's limiter, but reading scanout buffers usually needs DRM master or `CAP_SYS_ADMIN`, plus a privileged helper, modifier handling, cursor/plane composition, and hotplug support. Patch/upgrade Mutter is smaller and keeps the portal permission model. | Deferred alternative |
| Cap active connections at 32, with a 10-second TLS handshake deadline and a 30-second idle timeout. | Bounds connection threads, OpenSSL buffers, and unauthenticated socket lifetime without hurting a small LAN viewer set. | Done |
| Gate per-second diagnostics behind `--debug`/`ZYNC_DEBUG` and wait on conditions instead of polling every 1–2 ms. | Daily logs stay quiet, and idle encoder, sender, and injector threads sleep until work or a timeout arrives. | Done |

## Video encoding and transport

| Decision | Reason | Status |
| -------- | ------ | ------ |
| Default to H.264 via OpenH264 (`--video h264 --gpu cpu`) over HTTPS WebSocket, decoded by WebCodecs. | Permissive BSD-2-Clause software encoder works without a GPU and measured ~30–50 MB / ~5 ms per 1080p frame, much lower CPU and memory than libvpx VP9. | Done; requires `libopenh264-dev`. OpenH264 camera real-time mode is used for lower footprint. |
| Keep hardware H.264 opt-in with `--gpu auto`/`vaapi`/`nvenc`; never fall back between OpenH264 and hardware. | Offloads encode to Intel/AMD VA-API or NVIDIA NVENC when requested while keeping predictable behavior. | Done; `--gpu auto` tries VA-API then NVENC; selected backends fail clearly if unavailable. |
| Use inter-coded H.264 with periodic IDRs and forced IDRs when a viewer needs one. | All-intra needed too many bits during motion; a late viewer still needs a clean decode chain. | Done for all H.264 backends. |
| Remove the software x264 backend, keep only the dormant `src/video/x264.zig` wrapper, and never hook the codec path to it. | Removes the unconditional `libx264` link and GPL dependency; no x264 stub needs to be compiled because production code never imports the wrapper. | Removed; no production code imports or calls the x264 wrapper. |
| Implement H.264 CPU encoding with OpenH264 (`--video h264 --gpu cpu`). | BSD-2-Clause software encoder gives H.264 without GPL linkage; real-time constrained-baseline output works with WebCodecs. | Done; default path; ~30–50 MB and ~5 ms/frame at 1080p on a 6-core desktop CPU. |
| Implement direct VA-API encoding with libva/libva-drm. | Removes Debian's GPL FFmpeg build while keeping Intel/AMD hardware encoding; 4-thread BGRA→NV12 conversion writes packed H.264 AVCC. | Done; verified on Intel UHD 630 at 1080p (~11 MB init / ~37 MB steady, ~8 ms/frame). |
| Implement direct NVENC encoding by loading `libnvidia-encode.so.1` and `libcuda.so.1` dynamically with a vendored MIT `nvEncodeAPI.h`. | Removes FFmpeg linkage and any NVIDIA build-time library dependency; the driver interface is loaded at runtime. | Implemented and compile/load-path checked; requires an NVIDIA machine for runtime validation. |
| Remove FFmpeg from the build, package dependencies, and documentation. | Debian/Ubuntu FFmpeg is GPL-2.0+/GPL-3.0+ even when used through VA-API/NVENC wrappers; removing it keeps the binary permissive. | Done; linked runtime libraries are OS/desktop libraries plus libopenh264, libvpx, libva/libva-drm, and libturbojpeg. |
| Make GPU, libvpx, tile, and OpenH264 support optional at build time with Zig stubs. | A machine without development files or with `-Dgpu=false` must still build and run on its remaining encoders; NVENC is always available through dynamic loading. | Done; the Zig dispatcher and wrapper stubs report unavailable backends when libva-dev or optional libraries are absent. |
| Delegate video encoding to OpenH264 (CPU H.264), direct VA-API/NVENC (hardware H.264), libvpx (VP9/VP8), and libturbojpeg instead of implementing codecs in-tree. | Mature encoders with permissive licenses and no GPL runtime linkage. | See [Video encoding and library licenses](./limitations.md#video-encoding-and-library-licenses). |
| Keep codec glue in Zig; translate system libvpx/libturbojpeg headers at build time and retain only ABI-heavy low-level shims in C/C++. | Zig 0.17 removed `@cImport`; moving VP8/VP9, tile, dispatcher, and stub logic to Zig shrinks the C surface while keeping compiler-checked bindings. | Done; `src/c/` contains only PipeWire, the OpenH264 C++ shim, and the VA-API/NVENC shims. Tests cover VP8/VP9/tile wrappers and optional-library builds. |
| Encode every newly captured frame, capped by `--fps` from frame start. | Absolute deadline resets caused uneven spacing; a rate cap preserves capture timing without artificial drops. | Done |
| Default encoder target to 60 fps and request at least 60 fps from the portal. | Lower portal requests trigger Mutter's frame limiter, and 60 fps matches common displays. | Done |
| Keep `--max-bitrate` as a ceiling; adaptive bitrate is not implemented. | The current product targets a LAN, and adaptive control needs connection telemetry. | Limit |
| Keep raw zlib frames and the built-in test picture as browser fallbacks. | The viewer works before the encoder is live and on browsers without WebCodecs. | Done |
| Offer VP9 with `--video vp9` as an optional libvpx mode. | Better compression than VP8 for machines with CPU and memory headroom; libvpx is BSD-3-Clause. | Optional; requires `libvpx`; never selected automatically. |
| Offer VP8 with `--video vp8` as an optional lower-memory libvpx mode. | libvpx's VP9 token buffer and frame pool cost ~175–195 MiB at 1080p; VP8 uses ~60–80 MiB at lower compression efficiency. | Optional; never selected automatically. |
| Offer an experimental tile mode with `--video tiles` (branch `tile-mode`). | Uses 256×256 changed JPEG tiles via libturbojpeg, similar to VNC/SPICE dirty rectangles. It requires `libturbojpeg` development files at build time and is not the default. | Experimental |

## Browser presentation and input

| Decision | Reason | Status |
| -------- | ------ | ------ |
| Present decoded video frames on `requestAnimationFrame` and keep only the newest pending frame. | Aligns drawing with display vsync and drops stale decoded frames. | Done |
| Bound the browser decode queue (8 frames) and tile queue (2 packets), requesting a fresh keyframe/reset when exceeded. | A slow decoder no longer grows memory without limit; the stream recovers on an IDR or full-tile refresh. | Done |
| Use a canvas with `alpha: false` and `desynchronized: true`. | Lower-latency compositing for a full-screen video canvas. | Done |
| Coalesce mouse motion in the browser to one update per animation frame, and flush before clicks and wheel events. | Reduces WebSocket traffic and keeps pointer and click order correct. | Done |
| Queue input in a fixed 256-entry injector ring, coalescing pending motion and draining the queue per wake. | Prevents mouse-move floods from delaying keyboard or button events. | Done |
| Map browser mouse buttons to Linux evdev button codes. | Browser button indexes are not valid evdev codes. | Done |
| Keep input injection over the RemoteDesktop portal's D-Bus methods. | Matches the portal grant and avoids privileged device access. | Done |

## UI and lifecycle

| Decision | Reason | Status |
| -------- | ------ | ------ |
| Design login and viewer with the same dark glass style and Zync logo. | Consistent, readable interface with clear status and logout controls. | Done |
| Use `Cache-Control: no-store` for embedded pages, scripts, and styles. | A browser must not keep a stale client after a rebuild. | Done |
| Serve `/logout` as a POST endpoint that clears the session and cookie. | Gives browser users an explicit way to end the session. | Done |
| Poll the listener with `timeout = 100 ms` and stop active connections before exit. | Ensures Ctrl+C/SIGTERM/SIGHUP exit cleanly instead of hanging in `accept`. | Done |
| Show a live FPS badge in the viewer. | Makes capture and presentation rate visible during testing. | Done |
| Metadata cursor overlay (`cursor_mode = 4`) and resume-sharing are not implemented. | The cursor is currently embedded in the captured picture. | Limit |

## Tray, notification, and startup

| Decision | Reason | Status |
| -------- | ------ | ------ |
| Implement StatusNotifierItem and a minimal DBusMenu directly over D-Bus in the Zig binary. | Avoids linking libappindicator in the server; works with GNOME's AppIndicator extension and other SNI hosts. | Done |
| Show an `XAyatanaLabel` of `Zync` plus a menu with open, URL, and quit items. | Makes a background service visible and controllable without a terminal. | Done |
| Send one desktop notification with the LAN URL on launch. | Surfaces the address in the GNOME notification banner when the service starts. | Done |
| Ship a systemd user service enabled through `/etc/systemd/user/graphical-session.target.wants/zync.service`. | Starts Zync automatically at graphical login for every user without a per-user manual enable step. | Done |
| Recommend `gnome-shell-extension-appindicator` in the Debian package. | Stock GNOME Shell does not display SNI/AppIndicator icons without an extension. | Done |

## Architecture and lifecycle

| Decision | Reason | Status |
| -------- | ------ | ------ |
| Keep the binary modular internally (`net/`, `desktop/`, `auth/`, `video/`, `input/`, `web/`) with no public library API. | One deployable service; clear ownership boundaries without an ABI commitment. | Done |
| Use a thread per browser plus dedicated capture, encoder, injector, and tray threads. | Simple blocking I/O model for a few LAN viewers; isolates OpenSSL, PipeWire, D-Bus, and VA-API/NVENC calls. | Done — capped at 32 active connections |
| Keep the live path fixed-buffer only: `Slot` → encoder → `EncodedSlot` ring; queues are capped and motion is coalesced. | Predictable memory and backpressure without per-frame allocation. | Done |
| Make VA-API, libvpx, tile, and OpenH264 support optional at build time through Zig stubs; NVENC loads dynamically. | A checkout without libva-dev, libvpx-dev, libturbojpeg0-dev, or libopenh264-dev still builds and runs with the remaining encoders; NVENC uses the vendored header and runtime driver. | Done |
| Use OpenSSL memory BIOs with a per-connection mutex instead of a TLS framework. | Zig 0.17.0 has no TLS server; OpenSSL is present on the target desktop. | Done — concurrency needs stress tests |
| Use combined portal session plus atomic registries for late capture startup. | Browser connections can exist before the GNOME approval dialog returns. | Done — joinable threads and cancellable portal waits |
| Keep one live streaming model: `Slot` → encoder → `EncodedSlot` → sender. | The unused adaptive `Hub` path was removed; adaptive bitrate is out of scope. | Done |
| Target personal single-user LAN use first. | Cross-distro packaging beyond Debian/Ubuntu, cloud/NAT transport, and native macOS server work add cost without helping the primary use case. | Scope limit |
| Publish amd64/arm64 `.deb` packages from GitHub Releases with checksums, SBOM, attestations, and an install script. | Gives users a binary install path without requiring the Zig toolchain while keeping source builds documented. | Implemented in `.github/workflows/release.yml` and `docs/public/install.sh`. |

## Known limits and next decisions

- **Mutter 48.7 frame-limiter bug:** the portal delivers roughly 30–45 fps with uneven gaps at `max=60/1`. The fix landed in GNOME 51.2. Zync's encoder, sender, and tile path are not the bottleneck; logs show `enc fps = cap_fps`. The fix is backported in `scripts/mutter/0001-screen-cast-round-frame-interval.patch` and installed on this machine as a per-user `libmutter` override (`~/.local/lib/zync-mutter` with a systemd user drop-in for `org.gnome.Shell@wayland.service`). It takes effect after logging out and back in, because Wayland GNOME Shell cannot restart in place.
- **KMS/DRM alternative:** a privileged DRM capture helper would read the active scanout framebuffer and get compositor-rate frames, but it needs DRM master or `CAP_SYS_ADMIN`, handles tiled/compressed modifiers and cursor planes, and bypasses the portal permission and lock-screen boundary. It is not implemented.
- **Tile mode** is implemented as an experiment on branch `tile-mode`; it needs a build with `libturbojpeg` development files, inherits the Mutter capture cadence, and is not the default. The running service and current package build use OpenH264 H.264 by default; hardware VA-API/NVENC is opt-in with `--gpu auto`/`vaapi`/`nvenc`, and x264/FFmpeg have been removed.
- **Tray icon requires** `gnome-shell-extension-appindicator` on stock GNOME; without it the service and notification still work.
- **Adaptive bitrate, audio, multi-monitor, clipboard metadata, EIS input, and WebRTC** remain future work.
- **Licensing:** Zync is Apache-2.0 and links only permissive runtime libraries: OpenH264 (BSD-2-Clause), libvpx (BSD-3-Clause), libturbojpeg (BSD-3-Clause), libva/libva-drm/libdrm (MIT), OpenSSL (Apache-2.0), PipeWire (MIT), and PAM. The vendored NVIDIA `nvEncodeAPI.h` header is MIT-licensed and NVENC is loaded dynamically from the installed driver. x264 and FFmpeg have been removed; no x264 stub is compiled and the dormant x264 wrapper is never called. H.264 patent licensing remains a separate consideration. See [Video encoding and library licenses](./limitations.md#video-encoding-and-library-licenses).
- **Thread and ownership hardening:** capture, tray, and injector threads are joinable; portal waits cancel on shutdown; `startDesktop()` failure paths stop and join the injector before freeing the D-Bus connection; and active connections are capped at 32 with TLS handshake and idle timeouts.
- **Verification gap:** unit tests cover D-Bus wait cancellation, stream deadlines, and encoded-frame ordering/gaps. End-to-end coverage for delayed portal approval, early shutdown, TLS fragmentation/close, WebSocket stress, injector overflow, tray D-Bus, and package install is still missing. Release packages for amd64 and arm64 are built by `.github/workflows/release.yml`; a clean-GNOME smoke test on a release artifact is still manual.

## Related pages

- [Architecture](./architecture.md)
- [Operations](./operations.md)
- [API](./api.md)
- [Guide](./guide.md)
