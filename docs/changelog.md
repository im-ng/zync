---
title: Changelog
description: "Zync changelog: release notes, browser and WebSocket fixes, HTTPS support, H.264 streaming, input handling, and packaging updates."
---

# Zync — Changelog

> User-facing documentation lives in [`docs/`](./start.md) (published as Zync Docs). When this file and `docs/` disagree, trust `docs/`.

## 2027 — v0.2.0 release polish

- Added explicit two-way text clipboard sync in the viewer (**Paste to remote** / **Copy from remote**, 32 KiB limit): `NSPasteboard` on macOS and `wl-clipboard` on Linux.
- Tracked release notes under `docs/release-notes/`, updated README/roadmap/macOS docs for the 0.2.0 release, and added a tracked release-note check to the release checklist.
- Added macOS CI coverage on `macos-15` for formatting, Debug/ReleaseSafe tests, and a baseline ReleaseFast build.
- Pointed canonical docs metadata, sitemap/robots, and installer links at `https://zync.zerolabz.in/` and added `docs/public/CNAME`.
- Made `scripts/sync-docs.sh` portable on macOS so `bun run docs:build` works locally.

## 2026 — Experimental native macOS backend

- Added a compile-time platform seam: shared core stays portable, Linux portal/Mutter/PipeWire/tray code lives in `src/desktop/linux.zig`, and macOS uses `src/macos/backend.zig`; auth selects PAM or OpenDirectory in `src/auth/backend.zig`.
- macOS server now builds and runs with OpenSSL TLS, OpenDirectory login, ScreenCaptureKit capture, asynchronous VideoToolbox H.264 (keyframe priming, up to three frames in flight, pause/resume on viewer changes), CGEvent keyboard/pointer/button/scroll input with modifier tracking, and a macOS permission doctor. Missing Screen Recording falls back to the test picture.
- Replaced shared `std.os.linux` uses with `std.Io.randomSecure` and libc uid/pid; added a macOS CI job, native backend test, and updated README, guide, architecture, decisions, limitations, roadmap, and macOS docs. Signed app packaging, launchd, and macOS onboarding remain future work.
- Added `scripts/build-macos-dmg.sh` to build a `Zync.app` bundle (OpenSSL dylibs bundled and rewritten to `@rpath`, ad-hoc or Developer ID signing, optional notarization) plus `Zync-<version>.dmg` and checksum. Added `.github/workflows/release.yml` to build Linux `.deb`s, the macOS DMG, installer checksums, and SBOM for `v*` tags and publish them as GitHub Release assets with artifact attestations. Ad-hoc macOS DMGs remain workflow artifacts only; the DMG is attached to public releases only with Apple Developer ID signing/notarization secrets, since official macOS distribution is deferred until an Apple Developer Program account is available.
- Added a macOS AppKit menu-bar status item (Open Zync, Copy URL, Quit Zync), `LSUIElement` bundle mode, and app-bundle launch detection so launching from Applications no longer bounces a Dock icon.
- Hardened supply-chain checks: added Dependabot for GitHub Actions, CodeQL workflow analysis, CODEOWNERS ownership, latest pinned action releases, `persist-credentials: false` on checkouts, `zync-release.sigstore.json` attestation bundle as a release asset, a README OpenSSF Scorecard badge, and updated SECURITY/RELEASE_CHECKLIST verification instructions.

## 2026 — H.264/OpenH264 default, direct hardware, release packages, and lifecycle tools

- H.264 via OpenH264 software encoding is now the default (`--video h264 --gpu cpu`). Direct hardware H.264 is opt-in with `--gpu auto`/`vaapi`/`nvenc`. VP9/VP8 remain optional libvpx modes. Zync never silently falls back between encoders, and x264/FFmpeg have been removed (the dormant x264 wrapper is never called and no stub is compiled).
- Added a remove helper (`scripts/remove.sh`, installed as `/usr/bin/zync-remove`) and Debian `prerm`/`postrm` hooks to stop services and delete package/system/user Zync references.
- Added `scripts/dev-default.sh` for a fast Debug build and run with default settings.
- Added a GitHub Release workflow that builds amd64 and arm64 `.deb` packages with baseline CPU targets, SHA-256 checksums, an `install.sh` asset, SBOM, and GitHub artifact attestations, plus `docs/public/install.sh` (served at https://zync.zerolabz.in/install.sh) to install from those release assets.
- Aligned docs with the H.264/OpenH264 default, optional VP9/VP8, direct hardware H.264, release installation, and the GitHub hygiene files (`SECURITY.md`, `CONTRIBUTING.md`, release checklist, Scorecard, SBOM, pinned actions).
- Reduced the fixed 1080p buffer budget from about 72 MB to about 40 MB: two PipeWire capture buffers instead of four, a double-buffered capture slot instead of triple, and 1 MiB-floor encoded slots/connection buffers instead of 2 MiB.
- Added a low-memory `--video vp8` libvpx option (~60–80 MB encoder working set at 1080p instead of ~175–195 MB for VP9) and documented libvpx's internal memory costs.
- Paused PipeWire capture and encoding when no browser is connected and released the dmabuf mappings, capture-slot, conversion, output buffers, and codec context (~44 MB of frame buffers plus the encoder working set) while idle; the next viewer recreates them on demand.
- Removed the x264 dependency and CPU H.264 encoder. The dormant `src/video/x264.zig` wrapper is never called and no x264 C stub is compiled.
- Moved the libvpx VP8/VP9 wrappers, libturbojpeg tile wrapper, hardware dispatcher, and optional-library stubs into Zig. Zig 0.17 translates the system libvpx and libturbojpeg headers at build time (`src/cimport/`); the remaining C/C++ boundary is PipeWire, the OpenH264 C++ shim, and the direct VA-API/NVENC shims. Added VP8/VP9 and tile wrapper tests and verified default, tile-enabled, `-Dgpu=false`, optional-library-absent, and VA-API-absent builds.
- Added OpenH264 as the default software H.264 path (`--video h264 --gpu cpu`, BSD-2-Clause). At 1080p on a 6-core desktop CPU it encodes in about 4.7 ms/frame with ~30 MB init / ~46 MB steady RSS and decodes correctly in OpenH264.
- Replaced the FFmpeg-based GPU path with direct VA-API (`libva`/`libva-drm`) and dynamically loaded NVENC (vendored MIT `nvEncodeAPI.h`), removing FFmpeg from builds and packages. Direct VA-API verified on Intel UHD 630; NVENC compile/load-path verified for an NVIDIA test machine.
- Zync now builds with only permissive runtime codec dependencies: OpenH264 (BSD-2), libvpx/libturbojpeg (BSD-3), libva/libdrm (MIT); no GPL codec libraries are linked.
- Added `THIRD_PARTY_NOTICES.md` (and the packaged `/usr/share/doc/zync/third-party-notices.md` plus `LICENSE`/`copyright`) describing each third-party component, source versus binary distribution scope, and full permissive license texts.

## 2026 — WSS browser fix

- Fixed a TLS writer bug that duplicated the last vector element of every WebSocket message (`splat + 1` instead of `splat`), so browsers received doubled video frames, parsed the duplicate as garbage frames, and closed the connection with code 1006.
- Serialized all OpenSSL `SSL_read`/`SSL_write`/BIO access with a mutex; the reader and sender threads previously touched the same SSL object concurrently.
- Verified with a scripted TLS client that answers pings: 600 frames and 20 pings with no close over 20 seconds.

## 2026 — Stage 3 HTTPS

- `zync` now serves HTTPS with OpenSSL and the mkcert certificate, listening on all addresses by default (`0.0.0.0:7731`).
- Startup validates the certificate and key, and warns when the certificate expires within 14 days.
- Plain HTTP still requires `--insecure-http` and is rejected on non-loopback addresses.
- Verified with curl and the mkcert root CA: `https://localhost`, `https://127.0.0.1`, and `https://192.168.1.36` all returned 200; `/ws` without a cookie returned 401; plain HTTP to the TLS port failed.

## 2026 — Stage 2 web base

- `zync --listen 127.0.0.1 --insecure-http` serves a login page, a viewer, and static assets over plain HTTP on loopback.
- Login posts the account password to `/login`; PAM checks it, a 256-bit cookie is issued, and a failed attempt waits one second (doubling per failure, capped at a minute).
- `/ws` requires a live session cookie and an Origin header matching Host. It sends a JSON hello, JSON pings, and binary raw-debug frames of a moving test picture at 30 fps.
- The viewer draws those frames with WebCodecs-free `DecompressionStream` and `putImageData`; it has a status line and a placeholder "Resume sharing" button.
- Verified in a browser on localhost: login succeeds and the test picture moves. `references/verify.sh pipeline` passes all gates.

## 2026 — Stage 1 desktop probes

- `zync auth check` validates the desktop account password through PAM's Cockpit service. Empty passwords are refused immediately; wrong ones take 600 ms.
- `zync probe --out FILE` opens a GNOME portal session, captures one PipeWire frame, and writes a PPM. It prints the portal versions, cursor modes, negotiated format, and stream size.
- The D-Bus wire codec, bus client, and portal client live in `src/desktop/`. The PipeWire API is isolated in `src/c/zync_pw.c`.
- Verified on GNOME 48 on Wayland: `zync probe` wrote a 1920x1080 PPM of the real screen after one permission approval; `zync auth check` refused a wrong password. `zig build` and `zig build test` pass in Debug and ReleaseSafe.
- Deviation: GNOME 48 here rejects stored restore tokens on reuse, so each probe asks for approval again. zync always starts a fresh session.

## 2026 — Stage 0 scaffold

- The repository is a binary-first Zig 0.17.0 project. `zig build` installs `zync`.
- `zync --help`, `--version`, the `ZYNC_` flags, and startup validation work.
- The generic library root and the `zync-basic` example were removed. Zync has no importable module API.
- Documentation and configuration now describe the remote desktop server.
- Verified with `zig build`, `zig build test` in Debug and ReleaseSafe, and the full bootstrap and pipeline gates.
