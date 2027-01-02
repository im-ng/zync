---
title: macOS
description: "Use Zync from Safari, Chrome, Firefox, or the experimental native macOS server backend with ScreenCaptureKit, VideoToolbox, CGEvent, and OpenDirectory."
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

macOS uses a native backend behind the same HTTPS/WebSocket protocol. The
Linux server depends on GNOME portals, PipeWire, PAM, systemd, and D-Bus,
which macOS does not provide; the backend replaces them with the pieces below.

> [!WARNING]
> The macOS backend is experimental and **not an officially distributed
> release**. We do not distribute macOS binaries until an Apple Developer
> Program account provides Developer ID signing and notarization. Local DMG
> builds are ad-hoc and for testing only; unsigned/ad-hoc DMGs stay workflow
> artifacts and are not attached to public GitHub Releases.

**Native server backend:** the shared server builds and runs on macOS with
OpenSSL TLS, OpenDirectory password verification, ScreenCaptureKit capture,
VideoToolbox H.264 into the existing WebCodecs protocol, and CGEvent input.
When Screen Recording is unavailable it logs the permission error and keeps
serving the test picture. Screen Recording and input-control permissions are
required; input injection may still be blocked by Secure Input. The app bundle
runs as a menu-bar application with an `NSStatusItem` menu (Open Zync, Copy URL,
Quit Zync) and no Dock icon; launchd Login Item, official macOS binary
distribution, and permission/certificate onboarding remain future work.

| Linux dependency | macOS replacement |
| --- | --- |
| GNOME ScreenCast + PipeWire | ScreenCaptureKit (`SCStream`, `SCShareableContent`) |
| DMA-BUF / MemFd frames | `CVPixelBuffer` / IOSurface |
| Direct VA-API/NVENC | VideoToolbox `VTCompressionSession` H.264 (AVCC) |
| RemoteDesktop portal input | `CGEventPost` + Accessibility permission |
| PAM login | Local account authentication / PAM / OpenDirectory |
| systemd user service + tray | launchd LaunchAgent + AppKit `NSStatusItem` |
| Debian package | Signed/notarized `.pkg`/DMG or Homebrew cask |

Implementation status: shared protocol/assets, platform boundaries,
ScreenCaptureKit + VideoToolbox capture/encode, OpenDirectory auth, and
CGEvent input are in place. The app bundle includes the menu-bar `NSStatusItem`
(Open Zync, Copy URL, Quit Zync) and runs without a Dock icon. Remaining work is
lifecycle/onboarding (launchd Login Agent, permission and certificate guidance)
and signed/notarized packaging. Limits: lock/login screens remain unavailable;
permissions require user action; audio, multi-monitor, and WebRTC are out of
scope for the first macOS backend. Clipboard sync is manual text only
(32 KiB, `NSPasteboard`).

## Diagnostics

The `zync-spike` executable is built alongside `zync` on macOS as a focused
diagnostic tool for the native paths:

```bash
# Permission and display status
./zig-out/bin/zync-spike capture --status
./zig-out/bin/zync-spike input status

# One-shot capture and synthetic/capture streaming
./zig-out/bin/zync-spike capture --out /tmp/zync-shot.ppm
./zig-out/bin/zync-spike stream --source synthetic --port 7788
./zig-out/bin/zync-spike stream --source capture --width 1280 --height 720

# VideoToolbox smoke test
./zig-out/bin/zync-spike encode

# Input checks (after input-control permission is granted)
./zig-out/bin/zync-spike input move 0.5 0.5
./zig-out/bin/zync-spike input key KeyA
```

## DMG packaging

`scripts/build-macos-dmg.sh` builds `dist/Zync-<version>.dmg` containing
`Zync.app`, bundles the OpenSSL dylibs into `Contents/Frameworks` and rewrites
their install names to `@rpath`, signs the bundle (`-` for ad-hoc by default),
and writes a `.sha256` checksum:

```bash
./scripts/build-macos-dmg.sh
# Ad-hoc for local testing (TCC permissions reset after rebuilds)
./scripts/build-macos-dmg.sh --identity "Developer ID Application: ..." \
  --notary-profile <notarytool-profile>
```

The `Release` GitHub Actions workflow builds this DMG on `macos-15` for `v*`
tags as a workflow artifact for testing. If the `MACOS_CERT_P12`/
`MACOS_CERT_PASSWORD` secrets and Apple notarization secrets are configured, it
signs with Developer ID, notarizes the DMG, and attaches it to the GitHub
Release alongside the Debian packages, `install.sh`, SBOM, and checksums.
Without those secrets it publishes an ad-hoc DMG as a workflow artifact only;
it is **not** attached to public releases. Official macOS binary distribution
starts only when the Apple Developer Program signing/notarization path is in
place. Still missing for a polished installer: launchd LaunchAgent and
permission/certificate onboarding inside the app.

## See also

- [Guide](./guide.md) · [Testing on VMs](./testing-vms.md) · [Architecture](./architecture.md) · [Roadmap](./roadmap.md)
