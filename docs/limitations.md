---
title: Limitations
description: "Zync limitations: GNOME Wayland only, no X11 or lock-screen capture, trusted-LAN scope, and missing audio, clipboard, multi-monitor, and WebRTC support."
---

# Limitations

Zync works on a logged-in GNOME Wayland desktop and targets a trusted LAN. This page lists what the current implementation does not support, the known bugs, and the packaging gaps so you can plan around them.

> [!NOTE]
> Current behavior lives in the [Zync Documentation](./start.md). This page summarizes the boundaries; [Decisions](./decisions.md) explains why each one was chosen.

## Platform and session

| Area | Current limitation |
| ---- | ------------------ |
| Desktop | Linux with GNOME on Wayland only. X11, KDE Plasma, Sway, and other compositors are not supported. |
| Required services | Needs `xdg-desktop-portal`, `xdg-desktop-portal-gnome`, and a running PipeWire session. Missing portals stop capture or input. |
| Lock and login screens | A user-session program cannot capture or unlock the lock screen. The GDM login screen is available experimentally with `scripts/setup-prelogin.sh` or a local build of the `.deb` (Debian 13 / GNOME 48 only). See [Experimental](./experimental.md#pre-login-access). |
| Server operating system | Linux only. macOS works as a browser client; a native macOS server is not implemented. See [macOS](./macos.md). |
| Multiple sessions | One `zync` process serves one logged-in user session. There is no user switching or session chooser in the browser. |
| Multiple monitors | Multi-monitor viewing is not implemented. Zync streams the first source returned by the portal. |
| First-run approval | The first portal session shows a GNOME sharing dialog. Zync saves a restore token in `~/.config/zync/restore-token` and reuses it, but falls back to a fresh dialog if GNOME rejects the token. |
| Distribution support | Debian 13 GNOME Wayland is the reference target. Ubuntu, Fedora, Mint, Arch, and Omarchy still have cross-distro gaps: the PAM service is fixed to `cockpit`, non-Debian library paths need build overrides, the `.deb` is host-release-specific, Mint supports only its GNOME session, and tray extension package names differ. See [Testing on VMs](./testing-vms.md). |
| Mutter frame limiter | GNOME 48.7's Mutter delivers roughly 30–45 fps with uneven gaps at a 60 fps request. The backported patch in `scripts/mutter/` helps, but activating the per-user `libmutter` override requires logging out and back in because Wayland GNOME Shell cannot restart in place. GNOME 51.2 and newer have the upstream fix. See [Operations](./operations.md#mutter-487-frame-limiter-patch). |

## Video, browser, and input

| Area | Current limitation |
| ---- | ------------------ |
| Transport | H.264 by default (OpenH264; or direct hardware H.264 with `--gpu auto`/`vaapi`/`nvenc`, or optional VP9/VP8) over an HTTPS WebSocket, decoded with WebCodecs. WebRTC is not implemented, so there is no cloud relay, NAT traversal, or TURN support. Zync is LAN-only. |
| Adaptive bitrate | Not implemented. `--max-bitrate` is a ceiling only; the encoder does not adjust quality from connection telemetry. |
| Cursor overlay | Metadata cursor support (`cursor_mode = 4`) is not implemented. The cursor stays embedded in the captured picture. |
| Resume sharing | Not implemented. The viewer's **Resume sharing** button is disabled; if the portal session closes, restart Zync. |
| Audio and clipboard | Audio streaming and clipboard sharing are not implemented. |
| Multi-monitor | Viewing or selecting between multiple displays is not implemented. |
| Input devices | Keyboard, pointer, buttons, wheel, and drag work through the RemoteDesktop portal. EIS/touch input is not implemented. |
| H.264 mode (default) | H.264 with WebCodecs. OpenH264 software encoding is the default (`--gpu cpu`), ~30–50 MiB at 1080p. Direct hardware encoding is opt-in with `--gpu auto`/`vaapi`/`nvenc`; startup fails if the selected backend is unavailable, with no automatic fallback. x264 and FFmpeg have been removed. |
| VP9 mode | Optional `--video vp9`. It uses libvpx software encoding with WebCodecs and works without a GPU, but costs more CPU than H.264 and ~175–195 MiB of libvpx memory at 1080p (a 100 MiB token buffer plus frame pools). It requires a `libvpx` build and never falls back to H.264. |
| VP8 mode | Optional `--video vp8`. It is the libvpx option with lower memory than VP9 (~60–80 MiB at 1080p), lower compression efficiency, and no automatic codec fallback. |
| Tile mode | `--video tiles` is experimental. It sends changed 256×256 JPEG tiles, requires `libturbojpeg` development files at build time, inherits the same portal capture cadence, and is not the default. The packaged service uses OpenH264 H.264 by default. |
| GPU encoders | Direct VA-API (`libva`/`libva-drm`) is verified on Intel UHD 630. Direct NVENC dynamically loads the NVIDIA driver (`libnvidia-encode.so.1` and `libcuda.so.1`, API 12.1 / Linux driver 530.41+) and is compile/load-path verified but needs an NVIDIA GPU/driver for runtime verification. `--gpu auto` has no automatic software fallback; `--gpu cpu` selects OpenH264. |
| Browser support | The H.264, VP9, and VP8 paths need WebCodecs with support for the selected codec. Browsers without it fall back to the raw debug frame format. Browser-reserved shortcuts such as `Cmd+W` and `Cmd+R` cannot always be captured by the page. |
| Input release | `Ctrl+Alt+Shift` releases input to the browser, and window blur releases held keys. There is no separate keyboard-only capture mode. |

## Video encoding and library licenses

Zync does not implement H.264, VP9, or JPEG encoding itself. It captures frames, converts pixels, packets frames, and sends them to the browser, but the actual video encoding is delegated to permissive underlying libraries:

| Video path | Used by Zync | Underlying library | License | Distribution impact |
| --- | --- | --- | --- | --- |
| CPU H.264 (default) | `src/c/zync_openh264.cpp`, `src/video/openh264.zig` | OpenH264 | BSD-2-Clause (`libopenh264-dev`) | Permissive. Default with `--video h264 --gpu cpu`; ~30–50 MiB at 1080p (camera real-time mode). |
| GPU H.264, VA-API (opt-in) | `src/video/hw.zig`, `src/video/hw_gpu.zig`, `src/video/hw_vaapi.zig`, `src/c/zync_vaapi.c` | libva / libva-drm / libdrm | MIT | Permissive. Used with `--video h264 --gpu vaapi` or `--gpu auto` on Intel/AMD. |
| GPU H.264, NVENC (opt-in) | `src/video/hw_gpu.zig`, `src/c/zync_nvenc.c`, vendored `src/c/nvEncodeAPI.h` | NVIDIA NVENC driver interface (`libnvidia-encode.so.1`, `libcuda.so.1`) loaded dynamically at runtime | Header MIT; NVIDIA runtime driver supplied by the user | Permissive header, no build-time link dependency. Used with `--video h264 --gpu nvenc` or `--gpu auto` on NVIDIA. |
| VP9 / VP8 (optional) | `src/video/vp9.zig`, `src/video/vp8.zig`, `src/video/libvpx.zig`, `src/cimport/vpx.h` | libvpx | BSD-3-Clause (`libvpx-dev`) | Permissive and CPU-only. VP9 has higher compression and memory; VP8 uses less memory than VP9. |
| Experimental JPEG tiles | `src/video/tile.zig`, `src/video/tile_turbojpeg.zig`, `src/cimport/turbojpeg.h` | libturbojpeg (libjpeg-turbo) | BSD-3-Clause | Permissive. This path does not use H.264. |
| Removed: x264 / FFmpeg | `src/video/x264.zig` (dormant wrapper; no stub compiled) | None | x264 is GPL-2.0-or-later; Debian/Ubuntu FFmpeg is GPL-2.0+/GPL-3.0+ | Neither is linked or called. The dormant wrapper is not imported by production code, and no x264 C stub is compiled. |
| Browser decode | `src/web/app.js` | Browser's WebCodecs `VideoDecoder` | Supplied by the browser; Zync does not distribute an H.264 decoder | No server-side decoder license, but H.264 patent questions still apply to encoding and distribution. |

Zync's own source is **Apache-2.0**; the vendored NVIDIA `nvEncodeAPI.h` header is MIT-licensed. The compiled binary links system runtime libraries: OpenH264 (BSD-2-Clause), libvpx/libturbojpeg (BSD-3-Clause), libva/libva-drm/libdrm (MIT), OpenSSL (Apache-2.0), PipeWire (Expat/LGPL-2.1+ system library), PAM (BSD/GPL dual system library), and glibc (LGPL-2.1+ system library). No GPL codec library is linked: x264 and FFmpeg have been removed; no x264 stub is compiled and the dormant x264 wrapper is never called. VP8/VP9, tile encoding, the hardware dispatcher, and optional-library stubs live in Zig; Zig 0.17 translates the system libvpx and libturbojpeg headers at build time. The remaining C/C++ boundary is PipeWire, the OpenH264 C++ shim, and the VA-API/NVENC shims. NVENC is loaded dynamically from the installed NVIDIA driver at runtime. The Debian package from `scripts/build-deb.sh` contains the Zync binary, icon, systemd unit, license/copyright, and third-party notices; it declares runtime library packages in `Depends` rather than bundling them. See [Third-party notices](./licenses.md) for what exactly is in the source tree and in binary/package distributions, with full license texts and redistribution checklist.



H.264 patent licensing is a separate issue from copyright compliance. This is an engineering summary, not legal advice; confirm the distribution plan with counsel if needed.

## Security and deployment

| Area | Current limitation |
| ---- | ------------------ |
| Network scope | Built for a trusted LAN. There is no built-in public-internet exposure, reverse-proxy auth, or relay. |
| Certificate trust | HTTPS needs an mkcert certificate and the mkcert root CA imported on every client. Zync warns when the certificate expires within 14 days but does not renew it automatically. |
| Plain HTTP | Allowed only on loopback with `--insecure-http` for development. It must not be used on a LAN address. |
| Authentication | Login checks the Linux account password through PAM. There is no two-factor authentication, account picker, or per-user role separation; anyone who signs in controls the unlocked desktop. |
| Sessions | Sessions are capped at 32 concurrent entries, expire after 30 minutes idle or 12 hours total, and failed logins are delayed per address. There is no persistent audit log. |
| Connections | Active connections are capped at 32; TLS handshakes time out after 10 seconds and idle connections close after 30 seconds. |
| Tray icon | Stock GNOME does not show StatusNotifierItem icons without `gnome-shell-extension-appindicator`. Without it, the server and startup notification still work, but there is no tray menu. |
| Licensing | Zync is Apache-2.0 with a vendored MIT NVIDIA header; runtime libraries are system-linked permissive/OS components (OpenH264 BSD-2, libvpx/libturbojpeg BSD-3, libva/libdrm MIT, OpenSSL Apache-2.0, PipeWire/PAM/glibc as system libraries). x264 and FFmpeg are no longer linked. H.264 patent licensing is separate; see [Video encoding and library licenses](#video-encoding-and-library-licenses) and [Third-party notices](./licenses.md). |

## Packaging, diagnostics, and tests

| Area | Current limitation |
| ---- | ------------------ |
| Packaging | GitHub Releases provide amd64 and arm64 `.deb` packages built by the release workflow, plus `install.sh`, `.sha256` checksums, SBOM, and attestations. The packages are built on Ubuntu runners and carry that release's package dependencies, so build a package locally for other Debian/Ubuntu releases. There is no RPM, Flatpak, or AppImage yet. |
| `zync doctor` | Checks the session type, session bus, PipeWire, portal version, and certificate. It does not check the tray service yet. |
| Default logs | Per-second `zync-diag` and `cap_cb` diagnostics are off by default. Enable them with `--debug` or `ZYNC_DEBUG=1` when investigating capture or encoder timing. |
| Test coverage | CI covers formatting, unit tests, and the docs build. Unit tests cover D-Bus wait cancellation, stream deadlines, and encoded-frame ordering/gaps. End-to-end coverage for delayed portal approval, early shutdown, TLS fragmentation/close, WebSocket stress, injector overflow, tray D-Bus, and package install is still missing, and there is no coverage or benchmark job yet. |
| Clean-machine verification | The Debian package still needs a clean GNOME install check and CI verification. |
| Tablet / VM smoothness | Software-rendered VMs are suitable for functional checks, not 60 fps or GPU CPU-usage measurements. Use bare metal or GPU passthrough for performance checks. See [Testing on VMs](./testing-vms.md). |

## Not implemented yet

The following items are planned or under consideration and should not be expected in the current build:

- WebRTC transport as an opt-in alternative to HTTPS WebSockets.
- Metadata cursor overlay and resuming a closed portal sharing session.
- Adaptive bitrate control.
- Audio streaming, multi-monitor viewing, clipboard sharing, and EIS/touch input.
- A native macOS server backend.
- RPM, Flatpak, AppImage, and GPG-signed release artifacts.
- Cross-distro packaging beyond Debian/Ubuntu and a `/etc/pam.d/zync` PAM service.

See [Roadmap](./roadmap.md) for the current priorities and [Decisions](./decisions.md) for the rationale behind each limit.

## See also

- [Zync Documentation](./start.md) — the hub and mental model.
- [Guide](./guide.md) — setup and first login.
- [Operations](./operations.md) — packages, services, and troubleshooting.
- [Architecture](./architecture.md) — modules, threads, and data flow.
- [Decisions](./decisions.md) — design choices and alternatives.
- [Testing on VMs](./testing-vms.md) — QEMU test matrix and cross-distro blockers.
- [macOS](./macos.md) — browser client support and native server plan.
- [Roadmap](./roadmap.md) — next steps and later work.
