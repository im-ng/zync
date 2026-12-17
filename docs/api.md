---
title: CLI and API Reference
description: "Zync CLI and API reference: commands, flags, environment variables, HTTP endpoints, WebSocket messages, video modes, and frame formats."
---

# API

Zync has a command-line surface, not a library API. This page lists the commands, flags, and environment variables that exist today.

## Commands

| Command                         | Purpose                                                                                                                          | Status |
| ------------------------------- | -------------------------------------------------------------------------------------------------------------------------------- | ------ |
| `zync` or `zync run`            | Start the HTTPS server on port 7731 with the mkcert certificate. Plain HTTP is only for loopback testing with `--insecure-http`. | ✅     |
| `zync probe [--out FILE]`       | Check the portal, capture one frame, print diagnostics.                                                                          | ✅     |
| `zync auth check`               | Read a password from stdin and check it with PAM.                                                                                | ✅     |
| `zync doctor`                   | Check session type, D-Bus, PipeWire, certificate, and port.                                                                      | ✅     |
| `zync systemd-unit`             | Print the systemd user unit for a local checkout or script install.                                                              | ✅     |
| `zync --help`, `zync --version` | Help and version.                                                                                                                | ✅     |

## Flags

| Flag                 | Environment        | Default                       | Meaning                                                                       |
| -------------------- | ------------------ | ----------------------------- | ----------------------------------------------------------------------------- |
| `--listen ADDRESS`   | `ZYNC_LISTEN`      | `0.0.0.0`                     | Address to listen on.                                                         |
| `--port PORT`        | `ZYNC_PORT`        | `7731`                        | Port.                                                                         |
| `--cert FILE`        | `ZYNC_CERT`        | `~/.config/zync/zync.pem`     | mkcert certificate.                                                           |
| `--key FILE`         | `ZYNC_KEY`         | `~/.config/zync/zync-key.pem` | mkcert private key.                                                           |
| `--max-bitrate KBIT` | `ZYNC_MAX_BITRATE` | `12000`                       | Highest video bitrate.                                                        |
| `--fps N`            | `ZYNC_FPS`         | `60`                          | Target frame rate.                                                            |
| `--gpu MODE`         | `ZYNC_GPU`         | `cpu`                         | H.264 backend when `--video h264`: `cpu` (default; OpenH264 software encoding), `auto` (direct VA-API then dynamically loaded NVENC, hardware-only), `vaapi`/`nvenc` (direct hardware-only). Never falls back automatically. Ignored for `vp9`/`vp8`/`tiles`. |
| `--video MODE`       | `ZYNC_VIDEO`       | `h264`                        | Video mode: default `h264` (OpenH264 by default; direct hardware VA-API/NVENC with `--gpu auto`/`vaapi`/`nvenc`), optional `vp9`/`vp8` (libvpx), or experimental `tiles` (requires `libturbojpeg`). |
| `--insecure-http`    | none               | off                           | Plain HTTP on a loopback address, for development only.                       |
| `--debug`            | `ZYNC_DEBUG`       | off                           | Print per-second `zync-diag` capture, encoder, and sender diagnostics.        |

The Debian package is built with `scripts/build-deb.sh` and installs the user unit enabled at graphical login. See [Operations](./operations.md#running-at-login).

Flags win over environment variables. Both win over the defaults. Bad values fail at startup.

## Web endpoints

| Path                                 | Purpose                                                                             |
| ------------------------------------ | ----------------------------------------------------------------------------------- |
| `/`                                  | Login page.                                                                         |
| `/viewer`                            | Viewer page with the desktop canvas, FPS badge, and logout button.                  |
| `/login`                             | POST login using PAM.                                                               |
| `/logout`                            | POST logout; destroys the session and clears the cookie.                            |
| `/ws`                                | Authenticated WebSocket: binary video/tile frames, input, keyframe requests, pings. |
| `/app.js`, `/style.css`, `/zync.png` | Embedded viewer assets.                                                             |

## Frame formats

Binary messages have a 24-byte big-endian header (`type`, `flags`, `format`, `width`, `height`, `pts`, `duration`).

- `format = 0`: length-prefixed H.264 NALs for WebCodecs.
- `format = 1`: zlib-compressed RGBA debug frame.
- `format = 2`: tile packet (`u32` tile count, then tile x/y/width/height, JPEG length, JPEG bytes).
- `format = 3`: raw VP9 frame for WebCodecs (`video: "vp9"` in `hello`, codec string `vp09.00.51.08`).
- `format = 4`: raw VP8 frame for WebCodecs (`video: "vp8"` in `hello`, codec string `vp8`).

## See also

- [Guide](./guide.md) — setup.
- [Decisions](./decisions.md) — design rationale and limits.
- [Operations](./operations.md) — running at login and verification.
