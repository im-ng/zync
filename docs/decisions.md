---
title: Design Decisions
description: "Key Zync design choices: GNOME portals, fixed buffers, OpenH264 by default, PAM login, and experimental pre-login."
---

# Decisions

## Product and platform

- **One Zig 0.17 binary, no library API.** Owns server, protocols, and embedded browser assets.
- **Run inside the logged-in GNOME Wayland session.** Use `xdg-desktop-portal` ScreenCast + RemoteDesktop for capture and input; keep lock-screen capture out of scope.
- **Experimental GDM pre-login.** Use GDM's remote-display API plus Mutter's direct RemoteDesktop/ScreenCast backend and a virtual output when no user is logged in. Only one graphical GNOME session runs at a time.
- **HTTPS on port `7731` with mkcert.** Plain HTTP is loopback-only for development.
- **PAM (`cockpit` service) for normal login; PBKDF2-SHA256 hash for the pre-login passkey.** Session cookies are random, HttpOnly, Secure, expiring, and delayed on failures.
- **Compile-time platform backend.** Shared server code calls `src/desktop/backend.zig` (Linux portal/Mutter or macOS backend) and `src/auth/backend.zig` (PAM or OpenDirectory). Platform modules are isolated under `src/desktop` and `src/macos`; shared code uses `std.Io` randomness and libc `uid`/`pid` calls instead of `std.os.linux`.

## Portal, capture, and memory

- **One combined RemoteDesktop + ScreenCast portal session.** Pass `persist_mode = 2` and the restore token only on `RemoteDesktop.SelectDevices`; save the rotated token in `~/.config/zync/restore-token`; close the session on shutdown.
- **DMA-BUF first for portal capture, MemFd for direct pre-login capture.** Portal sessions map linear or Intel Y-tiled buffers (CPU detiler fallback) once for the stream lifetime. Headless remote sessions have no GPU device access, so direct capture offers no modifier and uses MemFd.
- **Fixed buffers and bounded queues.** Two capture buffers, a double-buffered `Slot`, a four-entry `EncodedSlot` ring (bitrate-sized with a 1 MiB floor), and a 256-entry input ring avoid per-frame allocation. Max 32 connections/sessions; TLS handshake timeout 10 s; idle timeout 30 s.
- **Pause when no viewer.** Release PipeWire mappings, frame buffers, conversion buffers, and encoder context; recreate on the next viewer. Per-second diagnostics are opt-in via `--debug`.

## Video

- **OpenH264 CPU H.264 by default.** BSD-2-Clause, works without a GPU, ~30–50 MiB at 1080p. Hardware H.264 is opt-in via direct VA-API or dynamically loaded NVENC; selected backends fail if unavailable, with no fallback to OpenH264 or libvpx.
- **Optional libvpx VP9/VP8 and experimental JPEG tiles.** VP8 uses less memory than VP9; tiles use libturbojpeg. x264 and FFmpeg are removed: no GPL codec linkage, and the dormant x264 wrapper is never compiled or called.
- **Codec glue in Zig.** libvpx, libturbojpeg, hardware dispatch, and optional stubs are Zig; build-time `translate-c` reads system headers. C/C++ remains only for PipeWire, OpenH264, VA-API, and NVENC.
- **Transport:** HTTPS WebSocket + WebCodecs; 60 fps target; `--max-bitrate` is a ceiling; no adaptive bitrate yet.

## Browser, tray, and lifecycle

- **Browser:** decode with WebCodecs, present on `requestAnimationFrame`, bound decode/tile queues, request keyframes on backlog; coalesce pointer motion to one update per frame; release input with `Ctrl+Alt+Shift` or window blur.
- **Clipboard:** explicit viewer buttons handle UTF-8 `text/plain` get/set (32 KiB cap), using `NSPasteboard` on macOS and `wl-paste`/`wl-copy` on Linux outside the input ring; no background push or non-text formats yet.
- **Mode-aware login page:** explicitly labels the pre-login passkey versus the Linux account password, and shows the 3-step pre-login sequence.
- **Tray:** StatusNotifierItem + minimal DBusMenu directly over D-Bus; one startup notification with the URL; **Control panel** launches `zync-hub` when installed on `PATH`, otherwise falls back to the browser. Needs `gnome-shell-extension-appindicator` on stock GNOME.
- **Service:** systemd user unit enabled globally at `graphical-session.target`; in remote pre-login sessions `ExecCondition=/usr/libexec/zync-service-check` skips it so the direct pre-login backend owns port `7731`. Clean shutdown closes connections, capture, encoder, input, and portal session; `/logout` clears the cookie.
- **Distribution:** GitHub Releases provide amd64/arm64 `.deb` packages with checksums, SBOM, attestations, and `install.sh`. The experimental macOS backend builds locally and has a DMG test script; official macOS binary distribution, Developer ID signing/notarization, launchd agent, and onboarding are deferred until an Apple Developer Program account is available. Cross-distro packaging, WebRTC, audio, multi-monitor, and EIS remain future work.

## Known limits

- GNOME 48.7 Mutter limits portal capture to ~30–45 fps; `scripts/mutter/` has the optional backport. GNOME 51.2+ has the fix.
- Portal dialog/token behavior needs `xdg-desktop-portal-gnome`; PAM service name is fixed to `cockpit`; non-Debian library paths need overrides.
- Full license details and texts live in [Third-party notices](./licenses.md); H.264 patent licensing is separate.

## Related pages

[Architecture](./architecture.md) · [Operations](./operations.md) · [API](./api.md) · [Guide](./guide.md) · [Experimental](./experimental.md)
