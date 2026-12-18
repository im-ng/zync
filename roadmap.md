# Zync — Roadmap

> [!NOTE]
> User-facing docs live in [`docs/`](docs/README.md) (published as Zync Docs). Current behavior is in `docs/`; this page records status and next steps. The stage-by-stage history is in [`plan.md`](plan.md).

## Current mode

- **Default video:** H.264 via OpenH264 software encoding (`--video h264 --gpu cpu`, the defaults). Hardware H.264 is opt-in with `--video h264 --gpu auto` using direct VA-API or dynamically loaded NVENC. `--video vp9` and `--video vp8` remain optional libvpx modes; Zync never falls back automatically, and x264/FFmpeg have been removed.
- **Tile mode:** experimental only (`--video tiles`, built with `libturbojpeg`). It is not the default, and the current package and service use OpenH264 H.264 by default.
- **Capture:** GNOME ScreenCast portal and PipeWire. GNOME 48.7's Mutter frame-limiter backport restores the 60 fps capture cadence.
- **Service:** systemd user unit started at graphical login by the Debian package, with a tray icon and startup notification.
- **Memory:** fixed buffers are two PipeWire capture buffers, two capture-slot buffers, four 1 MiB-floor encoded slots, and one I420 plane (about 40 MiB fixed at 1080p). The default OpenH264 encoder adds roughly 30–50 MiB at 1080p (~75–95 MiB total RSS); direct VA-API measured ~37 MiB steady on Intel UHD 630; optional libvpx VP8 uses ~60–80 MiB and VP9 ~175–195 MiB. With no browser connected, capture is paused and those mappings/frame/conversion buffers plus the codec context are released; the next viewer recreates them on demand.
- **Hardening:** active connections are capped at 32 with a 10-second TLS handshake deadline and a 30-second idle timeout; the listener binds exclusively so two Zync instances cannot share port 7731. Capture, tray, and injector threads are joinable, portal/D-Bus waits cancel on shutdown, and startup failure paths unwind cleanly. Streaming waits use condition variables instead of 1–2 ms polling, and `--debug`/`ZYNC_DEBUG=1` opts into per-second diagnostics.
- **Licensing and distribution:** Zync's own source is Apache-2.0 with a vendored MIT NVIDIA `nvEncodeAPI.h`; runtime dependencies are permissive system libraries with no GPL codec linkage (x264 and FFmpeg removed). Source and `.deb` packages carry `THIRD_PARTY_NOTICES.md` / `LICENSE` / Debian `copyright` notices, and the site installer lives at https://im-ng.github.io/zync/install.sh (source `docs/public/install.sh`).
- **Codec boundary:** VP8/VP9, tile encoding, the hardware dispatcher, and optional-library stubs live in Zig; `src/c/` contains only PipeWire, the OpenH264 C++ shim, and the direct VA-API/NVENC shims.

## Shipped

| Stage | Result | Status |
| ----- | ------ | ------ |
| 0 | CLI and build | ✅ |
| 1 | `zync probe` and `zync auth check` on the Linux desktop | ✅ |
| 2 | Login page, sessions, WebSocket, test picture | ✅ |
| 3 | HTTPS with mkcert | ✅ |
| 4 | Live H.264 video with fixed buffers, OpenH264 default, and direct VA-API/NVENC hardware options | ✅ |
| 5 | Keyboard and mouse control with coalescing | ✅ |
| 6 | `zync doctor`, `zync systemd-unit`, graceful shutdown, logout, tray icon, notification, Debian package | 🚧 Partial — metadata cursor overlay and resume sharing remain |
| 7 | WebRTC transport | ⏳ Planned |
| Hardening | Joinable capture/tray/injector threads, cancellable portal waits, ordered startup cleanup, one `EncodedSlot` streaming path, exclusive listener binding, 32-connection cap with TLS/idle timeouts, opt-in diagnostics, condition waits, idle buffer/codec release, and third-party notices in source/packages | ✅ |
| Codec boundary | VP8/VP9 libvpx, libturbojpeg tile, hardware dispatcher, and optional-library stubs moved to Zig; build-time translate-c bindings for system libvpx/libturbojpeg headers; VP8/VP9/tile tests and optional-library build matrix verified | ✅ |

## Codec boundary

The simple codec glue now lives in Zig:

- libvpx VP8/VP9 (`src/video/vp8.zig`, `src/video/vp9.zig`, `src/video/libvpx.zig`), libturbojpeg tiles (`src/video/tile.zig`, `src/video/tile_turbojpeg.zig`), the hardware dispatcher (`src/video/hw.zig`, `src/video/hw_gpu.zig`), and all optional-library stubs are Zig. Zig 0.17 removed `@cImport`, so `build.zig` translates the system libvpx and libturbojpeg headers (`src/cimport/`) with `std.Build.addTranslateC`.
- The remaining C/C++ boundary is the PipeWire bridge (`src/c/zync_pw.c`), the OpenH264 C++ shim (`src/c/zync_openh264.cpp`), and the direct VA-API (`src/c/zync_vaapi.c`) and NVENC (`src/c/zync_nvenc.c`) shims.
- Revisit the VA-API and NVENC shims only after the direct hardware paths are tested on real Intel/AMD and NVIDIA machines. Keep the OpenH264 C++ shim because OpenH264 exposes C++ classes.
- Verified with `zig build test` for the default build, tile-enabled build, `-Dgpu=false`, optional libraries absent, and VA-API absent with GPU enabled; local Intel VA-API and OpenH264 smoke tests encoded keyframes. NVENC runtime validation still needs an NVIDIA machine.

## Next best steps (personal use)

These come from the architecture review and target the personal LAN tool first.

| Priority | Step | Done when |
| -------- | ---- | --------- |
| P1 | Validate direct NVENC on a real NVIDIA GPU/driver (NVENC API 12.1+, Linux driver 530.41+). | `--video h264 --gpu nvenc` and `--gpu auto` produce keyframes and decode cleanly in WebCodecs on an NVIDIA machine; record performance/memory and fix any driver-specific issues. |
| P2 | Add end-to-end integration coverage for delayed portal approval + early shutdown, TLS fragmentation/close, WebSocket stress, injector overflow, tray D-Bus, and package install. | The suite covers these paths and runs in CI; unit tests already cover D-Bus wait cancellation, stream deadlines, and encoded-frame ordering/gaps. |
| P2 | Profile idle wakeups and tune the condition-wait timeouts and `--debug` diagnostics. | Idle CPU wakeups stay low while shutdown stays prompt. |

## Deferred / out of scope for personal use

Unless personal use changes, these stay out of scope for now:

- Metadata cursor overlay (`cursor_mode = 4`), resume-sharing after the portal closes, and a `zync doctor` tray check.
- Cross-distro packaging (Ubuntu, Arch, Mint), `/etc/pam.d/zync`, Arch library paths, and the QEMU VM matrix ([VM testing](docs/testing-vms.md)).
- Clean-machine Debian package verification and packaging CI.
- Tile mode productization, parallel tile encoding, and `SPA_META_VideoDamage`.
- macOS native server and the macOS browser verification matrix ([macOS](docs/macos.md)).
- WebRTC transport, adaptive bitrate, audio, multi-monitor, clipboard, EIS input, KMS/DRM capture, and further memory/CPU tuning beyond the current OpenH264 default and idle cleanup.
- GPG package signing and publishing workflows beyond the current amd64/arm64 `.deb` release assets with checksums, SBOM, attestations, and third-party notices.
- H.264 patent-licensing strategy for public binary distribution (copyright licensing and third-party notices are documented; patent licensing is separate).

The lock screen and login screen remain unavailable to the portal-based user-session service. Supporting them would require a privileged system/greeter component (for example KMS/DRM capture, system-level input injection, and GDM/PAM integration) and is intentionally out of scope.
