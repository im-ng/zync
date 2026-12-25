Zync 0.2.0 — macOS experimental backend
=======================================

NOT AN OFFICIAL DISTRIBUTION: this ad-hoc signed DMG is for local testing.
Official macOS binary distribution is deferred until an Apple Developer Program
account provides Developer ID signing and notarization.

Drag Zync.app to Applications.

This is an unsigned/ad-hoc prototype bundle; the menu-bar tray is included, but
the launchd Login Item and permission onboarding are not included yet.

Zync runs as a menu-bar app: after launch, look for the Zync icon in the menu
bar and choose "Open Zync", "Copy URL", or "Quit Zync". There is no Dock icon
and no regular window. The launchd Login Item and first-run permission
onboarding are not included yet.

Before first launch create an mkcert certificate in ~/.config/zync:

    mkdir -p ~/.config/zync
    mkcert -cert-file ~/.config/zync/zync.pem \
           -key-file ~/.config/zync/zync-key.pem \
           127.0.0.1 localhost <MAC-LAN-IP>

Or run loopback development mode without TLS:

    /Applications/Zync.app/Contents/MacOS/zync \
        --listen 127.0.0.1 --port 7789 --insecure-http

Grant permissions to Zync:
- Screen Recording: System Settings > Privacy & Security > Screen Recording.
- Input control:
  - macOS 27.3+: System Settings > Privacy & Security > System & App
    Protection Override, add Zync, and choose "Override System Protections".
  - Earlier macOS: System Settings > Privacy & Security > Accessibility.

Then open http://127.0.0.1:7789/ (or https://<LAN-IP>:7731/) from the menu
bar "Open Zync" item and sign in with your macOS account password. Quit from
the menu bar "Quit Zync" item.
