---
title: macOS
description: "Use Zync from Safari, Chrome, or Firefox on macOS, and why the server requires GNOME Wayland on Linux."
---

# macOS

## Browser client

Supported with no native app. On the Linux server, include the server's LAN IP in
the mkcert certificate; on the Mac, import `rootCA.pem` from `mkcert -CAROOT` into
Keychain Access and mark it trusted. Open `https://<LAN-IP>:7731` and sign in with
the Linux account password. Keep the mkcert root private key only on the server.

Test WebCodecs H.264/VP8/VP9 playback, login/logout, FPS badge, keyboard/Meta
keys, `Ctrl+Alt+Shift` release, right-click, wheel/trackpad scrolling, Retina
scaling, and browser-reserved shortcuts (`Cmd+W`, `Cmd+R`) on Safari, Chrome,
and Firefox.

## Server status

macOS as a server is not implemented; it needs a new backend behind the existing
HTTPS/WebSocket protocol. The Linux server depends on GNOME portals, PipeWire,
PAM, systemd, and D-Bus, which macOS does not provide.

| Linux dependency | macOS replacement |
| --- | --- |
| GNOME ScreenCast + PipeWire | ScreenCaptureKit (`SCStream`, `SCShareableContent`) |
| DMA-BUF / MemFd frames | `CVPixelBuffer` / IOSurface |
| Direct VA-API/NVENC | VideoToolbox `VTCompressionSession` H.264 (AVCC) |
| RemoteDesktop portal input | `CGEventPost` + Accessibility permission |
| PAM login | Local account authentication / PAM / OpenDirectory |
| systemd user service + tray | launchd LaunchAgent + AppKit `NSStatusItem` |
| Debian package | Signed/notarized `.pkg`/DMG or Homebrew cask |

Implementation order: keep protocol/assets shared, split platform boundaries,
add ScreenCaptureKit + VideoToolbox capture/encode first, then input injection,
auth/lifecycle, permission onboarding (Screen Recording + Accessibility), signing,
and CI. Limits: lock/login screens remain unavailable; permissions require user
action; audio, multi-monitor, clipboard, and WebRTC are out of scope for the first
macOS backend.

## See also

- [Guide](./guide.md) · [Testing on VMs](./testing-vms.md) · [Architecture](./architecture.md) · [Roadmap](./roadmap.md)
