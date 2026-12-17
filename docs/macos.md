---
title: macOS
description: "Use Zync from Safari, Chrome, or Firefox on macOS as a browser client, and understand why the server backend requires GNOME Wayland on Linux."
---

# macOS

The browser is a thin client. It receives H.264 by default (with VP9/VP8 selectable) over a WebSocket and sends keyboard and mouse events as JSON. That works from Safari, Chrome, or Firefox on macOS against a Linux server.

The Linux server depends on GNOME portals, PipeWire, PAM, systemd, and D-Bus. macOS does not provide those services. Supporting macOS as a server means adding a new capture, encode, input, auth, tray, and service backend behind the same web protocol.

## macOS as a Browser Client

Supported. No native macOS application is needed.

### Set up the certificate

1. Create the mkcert certificate on the Linux machine for the Linux machine's LAN address.
2. Copy `rootCA.pem` from `mkcert -CAROOT` to the Mac.
3. Open `rootCA.pem` in Keychain Access.
4. Add it to the login keychain and mark it as trusted.
5. Open `https://<LAN-IP>:7731` in Chrome, Firefox, or Safari.
6. Sign in with the Linux account password.

> [!WARNING]
> Keep the mkcert root private key on the Linux machine. Only copy `rootCA.pem` to client devices.

### Test on macOS

Check these browser behaviors on macOS:

- WebCodecs H.264 decoding (default) and optional VP9/VP8 decoding in Chrome, Firefox, and Safari.
- Login, logout, and the live FPS badge.
- Keyboard input, including `MetaLeft`/`MetaRight`, `ControlLeft`, `AltLeft`, and `ShiftLeft`.
- `Ctrl+Alt+Shift` input release.
- Right click, wheel direction, and trackpad scrolling.
- Browser-reserved shortcuts such as `Cmd+W` and `Cmd+R`. They are handled by the browser and cannot always be captured by the page.
- Full-screen and Retina display scaling.

## macOS as a Server

Not supported yet. This is a new backend, not a small port.

| Linux component | macOS replacement |
| --- | --- |
| GNOME ScreenCast portal and PipeWire capture | ScreenCaptureKit: `SCShareableContent`, `SCStream`, and `SCStreamOutput` |
| PipeWire dmabuf frames | `CVPixelBuffer` or IOSurface frames |
| Direct VA-API or NVENC | VideoToolbox `VTCompressionSession` H.264 with AVCC output |
| RemoteDesktop portal input | `CGEventPost` for keyboard, mouse, and scroll |
| PAM login | macOS local account authentication; evaluate PAM/OpenDirectory instead of copying a Linux PAM stack |
| systemd user service | launchd LaunchAgent in `~/Library/LaunchAgents` |
| StatusNotifierItem tray | AppKit `NSStatusItem` menu bar item |
| freedesktop notification | macOS User Notifications or Notification Center |
| XDG paths | `~/Library/Application Support/zync` and Keychain APIs |
| Debian package | Signed and notarized `.pkg` or DMG, or a Homebrew formula |

### Implementation Plan

1. **Keep the shared protocol.** Reuse the HTTPS server, login page, WebSocket protocol, frame slots, browser assets, and viewer on macOS.
2. **Split platform boundaries.** Move capture, encoding, input, authentication, service startup, tray, and notification behind platform interfaces.
3. **Add capture and encoding first.** Capture one display with ScreenCaptureKit and encode H.264 with VideoToolbox into the existing format `0` frames. Test decoding in Chrome, Firefox, and Safari on macOS.
4. **Add input injection.** Map browser `event.code` values to macOS virtual keycodes and post `CGEvent`s. Handle Accessibility permission and secure-input windows.
5. **Add authentication and lifecycle.** Verify the macOS account password, start at login with launchd, show a menu bar item, and send a startup notification.
6. **Add permissions onboarding.** Require Screen Recording and Accessibility approval in System Settings. The user must grant these permissions explicitly.
7. **Package and sign the app.** Sign and notarize the app, then ship a `.pkg`, DMG, or Homebrew cask. Test on both Apple Silicon and Intel Macs.
8. **Add macOS CI.** Build and run platform-independent tests on a macOS runner. Keep Linux server integration tests on Linux.

### Limits

- ScreenCaptureKit needs a modern macOS release. Set the minimum version before building.
- The lock screen and login screen are unavailable to a user-session program.
- Screen Recording and Accessibility permissions always need a user action.
- Audio, multi-monitor capture, clipboard sharing, and WebRTC remain out of scope for the first macOS server version.

## See Also

- [Guide](./guide.md) — Linux server setup.
- [Testing on VMs](./testing-vms.md) — Linux distribution testing.
- [Architecture](./architecture.md) — current server modules and threads.
- [Roadmap](./roadmap.md) — next platform steps.
