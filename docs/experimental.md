---
title: "Experimental: Zync Hub, WireGuard, and Pre-login"
description: "Optional Zync Hub control panel, WireGuard setup, and experimental GDM pre-login access on Debian 13 / GNOME 48."
---

# Experimental: Zync Hub, WireGuard, and Pre-login

These features are experimental and target Debian 13 with GNOME 48 and GDM 48.

## Zync Hub

`zync-hub` is an optional DVUI Wayland control panel. It shows and controls `zync.service` and `wg-quick@<interface>.service`, highlights missing dependencies, and copies quick-setup commands. The tray menu adds **Control panel**.

The `.deb` does not include `zync-hub`; build it with `-Dhub=true` and install it on `PATH`, otherwise **Control panel** (and clicking the tray icon) falls back to opening the browser.

```bash
zig build -Dhub=true -Doptimize=ReleaseFast
scripts/dev-hub.sh --wg-interface wg0
install -m 0755 zig-out/bin/zync-hub ~/.local/bin/zync-hub
```

Run it inside the GNOME Wayland session (or set `XDG_RUNTIME_DIR` and `WAYLAND_DISPLAY`). WireGuard control needs permission for the unit:

```bash
sudo scripts/setup-wireguard-polkit.sh --interface wg0 --user "$USER"
```

Without that rule, control actions fail with the error shown in the hub; start/stop the unit with `sudo systemctl` instead. The hub does not create keys, peers, configs, DNS, or firewall rules. DVUI/wio are MIT-licensed build dependencies fetched by Zig; they are not packaged.

## WireGuard quick start

1. Install `wireguard-tools` on both machines and generate one key pair per side:
   ```bash
   umask 077
   wg genkey | tee server.key | wg pubkey > server.pub
   wg genkey | tee client.key | wg pubkey > client.pub
   ```
2. Create `/etc/wireguard/wg0.conf` on the server (replace the keys):
   ```ini
   [Interface]
   Address = 10.8.0.1/24
   ListenPort = 51820
   PrivateKey = <server-private-key>

   [Peer]
   PublicKey = <client-public-key>
   AllowedIPs = 10.8.0.2/32
   ```
3. Create the client config with `Address = 10.8.0.2/24`, the server public key, `Endpoint = <server-ip>:51820`, `AllowedIPs = 10.8.0.0/24`, and `PersistentKeepalive = 25`.
4. Start the server with `sudo systemctl enable --now wg-quick@wg0.service`; start the client with `sudo wg-quick up wg0` or NetworkManager, then `ping 10.8.0.1`.
5. Allow WireGuard and restrict Zync to it:
   ```bash
   sudo ufw allow 51820/udp
   sudo ufw allow in on wg0 to any port 7731 proto tcp
   ```
6. Add the WireGuard IP to the mkcert certificate:
   ```bash
   mkcert -cert-file ~/.config/zync/zync.pem \
          -key-file ~/.config/zync/zync-key.pem \
          10.8.0.1 localhost 127.0.0.1
   ```
   Import `rootCA.pem` from `mkcert -CAROOT` on the client.
7. Start Zync (`systemctl --user start zync.service` or the hub) and open `https://10.8.0.1:7731`. Keep port `7731` off the public internet. To bind only WireGuard, set `ZYNC_LISTEN=10.8.0.1` in a systemd drop-in.

## Pre-login access

Pre-login shows the GDM login screen in Zync when no user is logged in. It uses GDM's remote-display API and Mutter's direct RemoteDesktop/ScreenCast D-Bus interfaces with a virtual 1920×1080 output, independent of any physical monitor.

Requirements: Debian 13 / GNOME 48 / GDM 48, a source build, an mkcert certificate, and ideally WireGuard. Disable GDM automatic login in `/etc/gdm3/daemon.conf` if you want the greeter after boot. A fresh package install has no TLS keys or pre-login passkey; create the `~/.config/zync` certificate first, then run setup to enable the trigger.

### Install

```bash
sudo scripts/setup-prelogin.sh          # from checkout
# or install the local package, then run the installed setup:
scripts/build-deb.sh
sudo scripts/setup-prelogin.sh --uninstall
sudo apt install ./dist/zync_0.2.0-1_$(dpkg --print-architecture).deb
sudo zync-prelogin-setup
```

Setup asks for a **pre-login passkey** and stores only a PBKDF2-SHA256 hash in `/etc/zync/prelogin/credential`. It is not your Linux account password. Options include `--listen`, `--port`, `--width`, `--height`, `--password-stdin`, and `--uninstall`. The `.deb` installs the unit but leaves it disabled; setup creates `/etc/zync/*` and runs `systemctl enable --now zync-prelogin.service`.

### Login sequence

The login page changes its label and step indicator for each stage:

1. **Zync pre-login page:** enter the **pre-login passkey** you set during setup (not your Linux password).
2. **GDM screen:** enter your **Linux account password** to log in to GNOME.
3. **Zync user-session page:** enter your **Linux account password** again (PAM) to authorize this browser. This is not the pre-login passkey; the browser session cookie does not survive the GDM handoff.

Local desktop sessions skip step 1 and use the normal portal `zync.service`.

Inspect the trigger with `systemctl status zync-prelogin.service`. Remove with `sudo apt purge zync` and `sudo scripts/setup-prelogin.sh --uninstall`.

### Limits

- Only the GDM login screen is supported; the lock screen inside a signed-in session is not.
- Only one graphical GNOME session can be active here. Logging in through Zync while another GNOME session is active can make GDM log out and replace it. Simultaneous local and remote sessions need a different seat/session architecture.
- The direct backend uses MemFd buffers so remote sessions without GPU device access still work; normal portal sessions keep DMA-BUF capture.
- `zync-prelogin-user` exits when its remote session ends. In remote sessions `zync.service` is skipped by `/usr/libexec/zync-service-check` to avoid port `7731` conflicts; local sessions still use it.
- The local `.deb` includes the pre-login hooks and setup command; published release packages do not yet.
