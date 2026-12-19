---
title: Testing on VMs
description: "Test Zync on Ubuntu, Fedora, Omarchy, Debian, Mint, and Arch in QEMU VMs and understand cross-distro blockers."
---

# Testing on VMs

Test functional behavior in a full desktop VM per distribution; use bare metal for frame-rate and GPU performance.

## Test matrix

| Target | Desktop | Check |
| --- | --- | --- |
| Debian 13 | GNOME Wayland 48.7 | Reference platform; test stock and optional Mutter backport |
| Ubuntu LTS | GNOME Wayland | Build `.deb` inside the guest; test from another LAN device |
| Fedora | GNOME Wayland | Build with `ZYNC_DEV_LIB_DIR=/usr/lib64`; useful before RPM packaging |
| Linux Mint | GNOME session only | Default Cinnamon/MATE/XFCE lack the GNOME portal backend |
| Arch Linux | GNOME Wayland | Rolling packages and non-multiarch paths |
| Omarchy | Hyprland (Arch) | Test `xdg-desktop-portal-hyprland` for combined RemoteDesktop + ScreenCast |

## Hardware encoding

VMs generally lack usable VA-API/NVENC. Use VMs for CPU paths (OpenH264, VP8/VP9) and protocol checks; use bare metal or GPU passthrough for hardware verification. `--gpu auto` has no automatic software fallback; `--gpu cpu` selects OpenH264.

## QEMU setup

Use a bridged `br0` network so another LAN device can reach the guest and test the browser from outside:

```bash
sudo apt install qemu-system-x86 qemu-utils libvirt-daemon-system virtinst virt-manager ovmf bridge-utils
# Create bridge on the default-route NIC (run locally, not over SSH):
sudo nmcli connection add type bridge ifname br0 con-name br0 stp no ipv4.method auto
sudo nmcli connection add type ethernet ifname eth0 master br0 con-name br0-eth0
sudo nmcli connection up br0
# Allow guests to use br0:
sudo mkdir -p /etc/qemu && echo "allow br0" | sudo tee /etc/qemu/bridge.conf
```

Create a VM per distro with `virt-install --network bridge=br0,model=virtio` (or the equivalent QEMU `-netdev bridge,id=net0,br=br0 -device virtio-net-pci,netdev=net0`). Use `--os-variant` from `osinfo-query os`. A NAT/default network is not reachable from other LAN devices without forwarding.

Install build dependencies inside the guest:

```bash
# Debian/Ubuntu
sudo apt-get install -y git curl mkcert libpipewire-0.3-dev libspa-0.2-dev \
  libpam0g-dev libssl-dev libvpx-dev libopenh264-dev libva-dev libturbojpeg0-dev \
  xdg-desktop-portal-gnome gnome-shell-extension-appindicator

# Fedora
sudo dnf install -y git curl mkcert pipewire-devel pam-devel openssl-devel \
  libvpx-devel openh264-devel libva-devel turbojpeg-devel \
  xdg-desktop-portal-gnome gnome-shell-extension-appindicator

# Omarchy (Hyprland)
sudo pacman -S --needed git curl mkcert pipewire libpam openssl libvpx openh264 \
  libva libjpeg-turbo xdg-desktop-portal-hyprland
```

Build and run a certificate for the guest LAN address:

```bash
IP="$(hostname -I | awk '{print $1}')"
mkdir -p ~/.config/zync
mkcert -install
mkcert -cert-file ~/.config/zync/zync.pem \
       -key-file ~/.config/zync/zync-key.pem "$IP" localhost 127.0.0.1
zig build -Doptimize=ReleaseFast   # add ZYNC_DEV_LIB_DIR=/usr/lib64 on Fedora if needed
./zig-out/bin/zync
```

Import the guest's `rootCA.pem` on the client, allow `7731/tcp` in the guest firewall if active, and open `https://<guest-ip>:7731` from another LAN device.

## Smoke checks

- Build: `zig build`, `zig build test`, and ReleaseSafe tests pass.
- Service: `systemctl --user is-active zync.service` returns `active` at graphical login.
- Logs: expected encoder line (`cpu (openh264)`, `vaapi (gpu)`, `nvenc (gpu)`, `vp9 (libvpx)`, or `vp8 (libvpx)`).
- Tray and startup notification work; **Open in browser** and **Quit Zync** work.
- Portal dialog appears once; later starts reuse the restore token.
- Browser login, video, keyboard, mouse, wheel, logout, and keyframe recovery work.
- Shutdown closes the portal session; `sudo apt remove zync` and `sudo zync-remove` clean up.

## Cross-distro blockers

1. **PAM service name** is fixed to `cockpit`; other distros need `/etc/pam.d/zync`.
2. **Library paths** default to Debian multiarch; set `ZYNC_DEV_LIB_DIR` (and include/lib overrides if needed) on Fedora/Arch.
3. **`.deb` is release-specific**; build inside each Debian/Ubuntu release. No RPM/Arch package script yet.
4. **Linux Mint** needs a GNOME session; Cinnamon/MATE/XFCE are unsupported.
5. **Tray extension package names** differ by distro; Omarchy uses Hyprland's tray.
6. **Omarchy/Hyprland** must provide both RemoteDesktop and ScreenCast portal capabilities; treat missing RemoteDesktop as a blocker.

## See also

- [Guide](./guide.md) · [Operations](./operations.md) · [Roadmap](./roadmap.md) · [macOS](./macos.md)
