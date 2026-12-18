---
title: "Experimental: Zync Hub, WireGuard, and Pre-login"
description: "Try the experimental Zync Hub DVUI control panel, reach Zync through a WireGuard tunnel, and enable GDM pre-login capture. Source build only."
---

# Experimental: Zync Hub, WireGuard, and Pre-login

Zync Hub is an experimental native control panel. Pre-login support is also experimental and currently targets Debian 13 with GNOME 48 and GDM. Both are source-build features rather than packaged release features.

The hub uses DVUI and its wio (Wayland/OpenGL) backend. It controls existing systemd units. It does not create WireGuard keys, manage peers, or change firewall rules.

## What the hub does

- Shows the `zync.service` user-service state.
- Starts, stops, and restarts `zync.service` with `systemctl --user`.
- Shows a WireGuard interface's link state, IPv4 addresses, and `wg-quick@<interface>.service` state.
- Highlights missing dependencies: the Zync user service, `wireguard-tools`/`wg-quick@.service`, or `/etc/wireguard/<interface>.conf`.
- Shows a **Quick setup** panel with the commands to install missing pieces and copy them to the clipboard.
- Starts and stops `wg-quick@<interface>.service` with `systemctl`.
- Adds a **Control panel** item to the Zync tray menu. Clicking the tray icon also tries to open the hub.

The WireGuard toggle runs a system service. It may fail with a polkit or permission error unless your user is allowed to manage that unit. The hub shows the error instead of hiding it. Commands run in a background worker with a 10-second timeout, and WireGuard actions pass `--no-ask-password` so they fail instead of leaving the window waiting on an authentication prompt.

The hub only toggles an existing interface unit. It does not create `/etc/wireguard/<interface>.conf` or grant privileges. If you want the button to work without a terminal or password prompt, grant your user permission to manage only that unit with a polkit rule. From a checkout, run:

```bash
sudo scripts/setup-wireguard-polkit.sh --interface wg0 --user "$USER"
```

The script writes a narrow `/etc/polkit-1/rules.d/50-zync-hub-wireguard-wg0.rules` rule for that user and unit. Restart the hub or click **Refresh** afterward. Alternatively, start the unit once with `sudo systemctl start wg-quick@wg0.service` and use the hub only to inspect status.

## Build and run the hub

You need Zig 0.17.0. The first hub build fetches DVUI, wio, and their other build dependencies with the Zig package manager. A normal Zync build does not fetch them.

```bash
zig build -Dhub=true -Doptimize=ReleaseFast
./zig-out/bin/zync-hub
```

Or build and run a release build with the helper:

```bash
scripts/dev-hub.sh
scripts/dev-hub.sh --wg-interface wg0
```

Use `--wg-interface NAME` or `ZYNC_HUB_WG_INTERFACE=NAME` to control a different WireGuard interface. The default is `wg0`.

Run the hub from the GNOME Wayland session. If you launch it from a TTY or SSH shell, make sure `XDG_RUNTIME_DIR=/run/user/$(id -u)` and `WAYLAND_DISPLAY=wayland-0` point at the session's Wayland socket.

The hub expects an installed `zync.service` user unit, which the Debian package provides. It controls the service; it does not run a separate copy of the Zync server. Put `zync-hub` in your `PATH` so the tray's **Control panel** item can launch it:

```bash
install -m 0755 zig-out/bin/zync-hub ~/.local/bin/zync-hub
```

If `zync-hub` is not in `PATH`, the tray falls back to opening the browser.

## WireGuard quick start

WireGuard provides the private network. Zync still uses HTTPS and PAM login on top of it.

1. Install `wireguard-tools` on the server and client. Generate one key pair for each side:

   ```bash
   umask 077
   wg genkey | tee server.key | wg pubkey > server.pub
   wg genkey | tee client.key | wg pubkey > client.pub
   ```

2. Create `/etc/wireguard/wg0.conf` on the server. Use the generated keys and a real peer public key:

   ```ini
   [Interface]
   Address = 10.8.0.1/24
   ListenPort = 51820
   PrivateKey = <server-private-key>

   [Peer]
   PublicKey = <client-public-key>
   AllowedIPs = 10.8.0.2/32
   ```

3. Create the client configuration. Replace the endpoint and keys:

   ```ini
   [Interface]
   PrivateKey = <client-private-key>
   Address = 10.8.0.2/24

   [Peer]
   PublicKey = <server-public-key>
   Endpoint = <server-public-ip>:51820
   AllowedIPs = 10.8.0.0/24
   PersistentKeepalive = 25
   ```

4. Start the server interface:

   ```bash
   sudo systemctl enable --now wg-quick@wg0.service
   ```

   Start the client with `sudo wg-quick up wg0` or import the configuration into NetworkManager. Confirm that the client can `ping 10.8.0.1`.

5. Allow WireGuard UDP on the server. Restrict Zync's TCP port to the WireGuard interface:

   ```bash
   sudo ufw allow 51820/udp
   sudo ufw allow in on wg0 to any port 7731 proto tcp
   ```

   Do not expose port `7731` directly to the public internet. If you use nftables, apply the equivalent rule for `iifname "wg0" tcp dport 7731 accept`.

6. Add the WireGuard address to the mkcert certificate on the server:

   ```bash
   mkdir -p ~/.config/zync
   mkcert -cert-file ~/.config/zync/zync.pem \
          -key-file ~/.config/zync/zync-key.pem \
          10.8.0.1 localhost 127.0.0.1
   ```

   Import `rootCA.pem` from `mkcert -CAROOT` on the remote client.

7. Start Zync through the hub or with `systemctl --user start zync.service`. Keep the default `--listen 0.0.0.0` and use the firewall rule above; this avoids starting Zync before the WireGuard interface exists. From the WireGuard client, open `https://10.8.0.1:7731` and sign in with your Linux password.

If you prefer to bind Zync only to the WireGuard address, start `wg0` first and set `ZYNC_LISTEN=10.8.0.1` in a systemd drop-in. Keep HTTPS enabled; `--insecure-http` is local testing only.

## Using the hub with the tray

After installing `zync-hub` in `PATH`:

1. Start the hub with `zync-hub` or use the tray menu.
2. Use **Start WireGuard** / **Stop WireGuard** to control `wg-quick@wg0.service`.
3. Use **Start Zync** / **Stop Zync** / **Restart Zync** to control the user service.
4. Click **Control panel** in the Zync tray menu to reopen the hub.

## Pre-login access

The experimental pre-login mode shows the GDM login screen in Zync before any user is logged in. It uses GDM's remote-display API and Mutter's direct RemoteDesktop/ScreenCast D-Bus interfaces, so a browser can reach the greeter through the same HTTPS/WebSocket/OpenH264 pipeline without an RDP client.

Requirements:

- Debian 13 with GNOME 48 and GDM 48.
- A source build: `zig build -Doptimize=ReleaseFast`.
- An mkcert certificate for the server, usually in the setup user's `~/.config/zync/`.
- `wireguard-tools` if you want to restrict access to the WireGuard interface; the setup script installs the user-session and GDM hooks only.

Install it with root:

```bash
sudo scripts/setup-prelogin.sh
```

It asks for a new **remote-login gate password** (entered twice). The password is stored as a PBKDF2-SHA256 hash in `/etc/zync/prelogin/credential` and is not your Linux account password.

The checkout script installs `zig-out/bin/zync` as `/usr/bin/zync`; when run as installed `/usr/sbin/zync-prelogin-setup`, it uses the package binary. It installs the static pre-login templates, `/etc/zync/prelogin.conf`, TLS materials under `/etc/zync/prelogin/`, a system trigger service, and GDM/XDG autostart hooks. Use `--listen ADDRESS` (for example `--listen 10.8.0.1`), `--port`, `--width`, and `--height` to override the defaults (`0.0.0.0:7731`, `1920x1080`). Use `--password-stdin` for non-interactive setup and `--uninstall` to remove the installed components.

GDM automatic login skips the login screen at boot. To make the greeter reachable after boot, disable `AutomaticLoginEnable` in `/etc/gdm3/daemon.conf` and reboot. After a normal logout, the trigger service creates a remote greeter when no active user session exists and a local greeter is running. When a browser opens `https://<server>:7731`, it enters the gate password, sees the GDM screen, logs in to GNOME, and then reconnects to the normal Zync login page for that Linux user. The user password uses PAM; after login, remote sessions use the direct Mutter backend, while local desktop logins keep the normal portal service.

Keep port `7731` restricted to WireGuard or the LAN. The script defaults to all interfaces for compatibility, so add a firewall rule such as:

```bash
sudo ufw allow in on wg0 to any port 7731 proto tcp
```

The setup installs `zync-prelogin.service`, which runs the trigger as the `zync-prelogin` system user. Inspect it with:

```bash
systemctl status zync-prelogin.service
```

### Install from a local `.deb`

The package owns `/usr/bin/zync`, `/usr/sbin/zync-prelogin-setup`, the static GDM/XDG hooks, the trigger service, and the D-Bus policy, but leaves pre-login disabled until the setup command creates the gate credential and enables it.

```bash
scripts/build-deb.sh --no-build
sudo scripts/setup-prelogin.sh --uninstall   # remove a prior checkout-based setup if present
sudo apt install ./dist/zync_0.1.0-1_$(dpkg --print-architecture).deb
sudo zync-prelogin-setup
```

Then disable GDM automatic login in `/etc/gdm3/daemon.conf` if you want the login screen at boot, and log out or reboot. Open `https://<server>:7731`, enter the remote-login gate password, sign in at the GDM login screen, then enter your Linux password on the user-session Zync login page. Remove everything with:

```bash
sudo apt purge zync
sudo scripts/setup-prelogin.sh --uninstall   # checkout-only extras if any remain
```

Pre-login limits:

- The lock screen inside an already-logged-in GNOME session remains unavailable; this is remote login at the GDM greeter.
- GDM's remote greeter has no physical monitor, so the direct backend creates a virtual Mutter output at the configured PipeWire capture size. Capture size defaults to `1920x1080` and is independent of any physical monitor; change `width`/`height` in `/etc/zync/prelogin.conf` if needed. The direct path logs the negotiated `size` and `requested` dimensions, uses MemFd buffers because headless remote sessions have no GPU device access for DMA-BUF, and drops transient frames whose size does not match the fixed encoder geometry. Local portal sessions keep DMA-BUF capture.
- In a remote prelogin user session, `zync.service` is skipped by `ExecCondition=/usr/libexec/zync-service-check`; the direct backend started by `org.zync.PreloginUser.desktop` owns port `7731` there. Local desktop sessions still use the normal portal-based `zync.service`.
- A physical local login while a remote headless session exists is treated by GDM as a conflicting session and prompts to stop it; GDM does not support local and remote sessions on the same seat. After stopping the remote session, the remote-user server exits, the port is released, and the local session's normal Zync service starts.
- After login the browser asks for the Linux password again on the user-session Zync login page; seamless one-time handoff is not implemented yet.
- The trigger and direct backend rely on GNOME 48/GDM 48 D-Bus behavior and are not a cross-distro or multi-user guarantee.
- The local `.deb` includes the static pre-login hooks and `zync-prelogin-setup`; published release packages do not include this yet.

## Experimental limits

- Source build only; there is no `.deb` package or installer entry for the hub yet.
- The hub does not generate keys, peers, QR codes, DNS, or firewall rules.
- WireGuard control needs a polkit rule, an authentication agent, or a manual `sudo systemctl` command.
- Tray click behavior depends on `gnome-shell-extension-appindicator`. The menu item is the reliable path.
- The hub requires a Wayland graphical session with OpenGL available.
- DVUI and its wio backend are MIT-licensed; their build-time dependencies are fetched by Zig and are not vendored in this repository or included in Zync's package.
