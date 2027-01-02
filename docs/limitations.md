---
title: Limitations
description: "Zync limitations, supported platforms, and third-party codec licenses."
---

# Limitations

Zync targets a logged-in desktop on a trusted LAN: GNOME Wayland on Linux, or
the experimental native macOS backend.

## Platform and session

| Area | Limit |
| --- | --- |
| Desktop | Linux GNOME Wayland (portals + PipeWire) or experimental native macOS backend (ScreenCaptureKit + VideoToolbox + CGEvent + OpenDirectory). |
| macOS permissions | Screen Recording and input-control permission must be granted to the app running Zync (macOS 27.3+ uses System & App Protection Override); Secure Input can block key injection. The app bundle runs as a menu-bar item; no official macOS binary distribution until Apple Developer Program signing/notarization, and no launchd agent or onboarding yet. |
| Required services | `xdg-desktop-portal`, `xdg-desktop-portal-gnome`, and PipeWire must run in the session. |
| Lock and login screens | Lock screen is unavailable from a user session. GDM login screen is experimental on Debian 13 / GNOME 48 ([Experimental](./experimental.md#pre-login-access)). |
| Multiple sessions | No browser user switching or session chooser. Experimental pre-login follows GDM's single graphical-session behavior and can replace an existing GNOME session. |
| Multiple monitors | Streams the first portal source only. |
| First-run approval | The first portal session shows a GNOME sharing dialog; the restore token is reused later. |
| Distribution support | Debian/Ubuntu GNOME Wayland is the reference. Other distros have PAM, library-path, and packaging gaps ([Testing on VMs](./testing-vms.md)). |
| Mutter 48.7 | Portal capture is ~30–45 fps without the optional backport; GNOME 51.2+ has the upstream fix ([Operations](./operations.md#mutter-487-frame-limiter-patch)). |

## Video, browser, and input

| Area | Limit |
| --- | --- |
| Transport | H.264 by default (OpenH264 CPU; direct VA-API/NVENC hardware opt-in), optional libvpx VP8/VP9, or experimental JPEG tiles over HTTPS WebSocket + WebCodecs. No WebRTC, relay, or NAT traversal. |
| macOS video | Experimental backend uses VideoToolbox H.264 only; Linux GPU modes, libvpx, and JPEG tiles do not apply. |
| Adaptive bitrate | Not implemented; `--max-bitrate` is a ceiling. |
| Cursor / resume / audio | Metadata cursor overlay, resume after portal close, and audio are not implemented. |
| Clipboard | Explicit **Paste to remote** / **Copy from remote** text sync through the viewer buttons, capped at 32 KiB. No images, files, rich formats, or automatic background push. Requires HTTPS, browser clipboard permission/user gesture, and on Linux `wl-clipboard` (`wl-paste`/`wl-copy`) with Wayland clipboard access; macOS uses `NSPasteboard`. |
| Input | Keyboard, pointer, buttons, wheel, and drag work through RemoteDesktop on Linux or `CGEventPost` on macOS; EIS/touch is not implemented. `Ctrl+Alt+Shift` releases input. |
| Browser | Needs WebSocket and WebCodecs for H.264/VP8/VP9; browsers without it fall back to raw debug frames. Browser-reserved shortcuts cannot always be captured. |
| Hardware H.264 | `--gpu auto|vaapi|nvenc` fails if unavailable and never falls back to OpenH264. VA-API is verified on Intel UHD 630; NVENC is compile/load-path verified but still needs NVIDIA hardware validation. |
| Tiles | Experimental; requires `libturbojpeg` at build time and is not the packaged default. |

## Video encoding and library licenses

Zync implements no codec itself. It uses system libraries or dynamically loaded drivers:

| Path | Library | License / notes |
| --- | --- | --- |
| CPU H.264 (default) | OpenH264 | BSD-2-Clause; `libopenh264-dev` |
| VA-API H.264 | libva / libva-drm / libdrm | MIT; Intel/AMD hardware, `--gpu vaapi` |
| NVENC H.264 | NVIDIA driver via vendored `nvEncodeAPI.h` | Header MIT; driver loaded at runtime, `--gpu nvenc` |
| VP9 / VP8 | libvpx | BSD-3-Clause; `libvpx-dev` |
| JPEG tiles | libturbojpeg | BSD-3-Clause; `libturbojpeg0-dev` |
| Browser decode | WebCodecs `VideoDecoder` | Supplied by the browser |
| macOS capture/encode/input/auth | ScreenCaptureKit, VideoToolbox, CoreMedia, CoreVideo, CoreGraphics, ApplicationServices, OpenDirectory | macOS system frameworks; not bundled |
| Removed | x264 / FFmpeg | Not linked or called; no x264 stub compiled |

Zync's own source is Apache-2.0. Runtime system libraries include OpenSSL
(Apache-2.0), PipeWire, PAM, glibc, and macOS system frameworks. The `.deb`
declares runtime packages in `Depends` rather than bundling them. Full notices
and license texts are in [Third-party notices](./licenses.md). H.264 patent
licensing is separate from copyright; consult counsel for public distribution.

## Security, packaging, and tests

| Area | Limit |
| --- | --- |
| Network scope | Trusted LAN only; no public-internet exposure, relay, reverse-proxy auth, or built-in firewall. |
| Certificate | Requires mkcert root CA on every client; Zync warns 14 days before expiry but does not renew. |
| Authentication | PAM Linux account password (normal/pre-login) or OpenDirectory local account password on macOS; PBKDF2 pre-login passkey. No 2FA, account picker, role separation, or audit log. |
| Sessions | Cookie sessions expire after 30 minutes idle or 12 hours; failed logins delay per address. Experimental pre-login asks for the Linux password again after GDM login. |
| Packaging | Release `.deb` for amd64/arm64 only; no RPM, Flatpak, AppImage, signed/notarized macOS app, or GPG signing yet. Experimental pre-login is in local `.deb` builds only. |
| Diagnostics | `zync doctor` checks basic environment; `--debug` enables per-second logs. No automated end-to-end browser/portal test suite or benchmarks yet. |

## Not implemented yet

WebRTC, adaptive bitrate, metadata cursor overlay, resume sharing, audio,
automatic clipboard push and non-text clipboard formats, multi-monitor,
EIS/touch, signed/packaged macOS app distribution, and cross-distro packaging
beyond Debian/Ubuntu.

## See also

- [Guide](./guide.md) · [Operations](./operations.md) · [Decisions](./decisions.md) · [Licenses](./licenses.md)
