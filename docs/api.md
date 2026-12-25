---
title: CLI and API Reference
description: "Zync commands, flags, environment variables, HTTP endpoints, WebSocket protocol, and frame formats."
---

# API

## Commands

| Command | Purpose |
| --- | --- |
| `zync` / `zync run` | Start HTTPS on port `7731` with the mkcert certificate |
| `zync probe [--out FILE]` | Capture one portal frame as a PPM |
| `zync auth check` | Check a password from stdin through PAM |
| `zync doctor` | Check session, D-Bus, PipeWire, certificate, port |
| `zync systemd-unit` | Print the systemd user unit |
| `zync --help` / `--version` | Help and version |

Internal commands used by pre-login hooks: `zync prelogin-greeter`, `zync prelogin-user`, and `zync credential-hash`.

## Flags

| Flag | Environment | Default | Meaning |
| --- | --- | --- | --- |
| `--listen ADDRESS` | `ZYNC_LISTEN` | `0.0.0.0` | Bind address |
| `--port PORT` | `ZYNC_PORT` | `7731` | HTTPS port |
| `--cert FILE` | `ZYNC_CERT` | `~/.config/zync/zync.pem` | Certificate |
| `--key FILE` | `ZYNC_KEY` | `~/.config/zync/zync-key.pem` | Private key |
| `--max-bitrate KBIT` | `ZYNC_MAX_BITRATE` | `12000` | Bitrate ceiling |
| `--fps N` | `ZYNC_FPS` | `60` | Target frame rate |
| `--video MODE` | `ZYNC_VIDEO` | `h264` | `h264`, `vp9`, `vp8`, or `tiles` |
| `--gpu MODE` | `ZYNC_GPU` | `cpu` | For H.264: `cpu` (OpenH264), `auto`, `vaapi`, `nvenc`; no fallback |
| `--insecure-http` | — | off | Plain HTTP on loopback only |
| `--debug` | `ZYNC_DEBUG` | off | Per-second capture/encode/send diagnostics |

Flags win over environment variables. Invalid values fail at startup.

## Web endpoints

| Path | Purpose |
| --- | --- |
| `/` | Login page; copy and step indicator depend on mode (pre-login passkey, Linux password, local Linux login, or macOS account login) |
| `/viewer` | Desktop canvas, FPS badge, input capture, logout |
| `/login` | POST password: pre-login mode verifies the configured passkey hash; otherwise PAM (Linux) or OpenDirectory (macOS) verifies the account password |
| `/logout` | POST logout; clears session and cookie |
| `/ws` | Authenticated WebSocket for video/tile frames, input, keyframe requests, pings |
| `/app.js`, `/style.css`, `/zync.png` | Embedded assets |

Pre-login sequence: page 1 uses the **pre-login passkey** from `zync-prelogin-setup`; GDM then prompts for the Linux account password; after login, the Zync page prompts for the **Linux account password** again through PAM, not the pre-login passkey.

## Frame formats

Binary WebSocket messages start with a 24-byte big-endian header: type, flags, format, width, height, PTS, duration.

- `format = 0`: length-prefixed H.264 NALs for WebCodecs
- `format = 1`: zlib-compressed RGBA debug frame
- `format = 2`: tile packet (tile count, each x/y/w/h, JPEG length, JPEG bytes)
- `format = 3`: raw VP9 frame for WebCodecs
- `format = 4`: raw VP8 frame for WebCodecs

## See also

- [Guide](./guide.md) · [Operations](./operations.md) · [Architecture](./architecture.md) · [Experimental](./experimental.md)
