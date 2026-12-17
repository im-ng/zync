---
title: Changelog
description: "Zync changelog: release notes, browser and WebSocket fixes, HTTPS support, H.264 streaming, input handling, and packaging updates."
---

# Zync — Changelog

> User-facing documentation lives in [`docs/`](./start.md) (published as Zync Docs). When this file and `docs/` disagree, trust `docs/`.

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
