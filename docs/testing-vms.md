---
title: Testing on VMs
description: "Test Zync in QEMU VMs: Fedora, Ubuntu, and Omarchy Linux on a bridged network for outside access, plus Debian, Mint, and Arch checks."
---

# Testing on VMs and Other Linux Distributions

Zync runs inside a GNOME Wayland session. Test changes in a full desktop VM on every supported distribution before calling a release done.

## What / Why

We target Debian, Ubuntu, Fedora, Linux Mint with GNOME, and Arch Linux.

Each distribution ships different GNOME versions, package names, library paths, PAM configuration, and systemd unit placement.

A build that works on Debian trixie is not proof that another distribution works.

Omarchy Linux is tracked separately: it is Arch-based and ships Hyprland instead of GNOME, so it tests whether the Hyprland portal stack can provide the RemoteDesktop and ScreenCast session Zync expects.

Use a VM for installation, login, tray, portal, input, and protocol checks.

Use bare metal for frame-rate and GPU performance checks.

```mermaid
flowchart LR
    iso[Distro installer] --> vm[GNOME VM]
    repo[Repository checkout] --> vm
    vm --> pkg[Build and package inside the guest]
    pkg --> checks[Service, tray, portal, browser, input]
    checks --> report[Record pass or failure]
```

## Test Matrix

| Target | Desktop | What to check |
| --- | --- | --- |
| Ubuntu LTS | GNOME Wayland | QEMU VM on the `br0` bridge. Build the `.deb` inside the Ubuntu release. Do not assume a Debian `.deb` installs because package versions and sonames differ. Test browser access from outside the guest over its LAN address. |
| Fedora Workstation | GNOME Wayland | QEMU VM on the `br0` bridge. Build with `ZYNC_DEV_LIB_DIR=/usr/lib64` and test browser access from another LAN device. Useful before adding RPM packaging. |
| Omarchy Linux | Hyprland Wayland (Arch-based) | QEMU VM on the `br0` bridge. No GNOME shell: install `xdg-desktop-portal-hyprland` and test whether the combined RemoteDesktop + ScreenCast portal session works. Record portal failures as backend gaps. |
| Debian 13 trixie | GNOME Wayland, GNOME 48.7 | Reference platform. Stock Mutter hits the frame-limiter bug; test both stock and the documented backport. |
| Linux Mint | GNOME session only | Default Cinnamon, MATE, and XFCE sessions do not provide the GNOME ScreenCast/RemoteDesktop portal stack. Mark them unsupported or install a GNOME session for the test. |
| Arch Linux | GNOME Wayland | Rolling GNOME version and non-multiarch library paths. Test with stock packages. |

> [!WARNING]
> Do not judge 60 fps smoothness or GPU CPU usage inside a software-rendered VM. Use bare metal or GPU passthrough for performance checks. A VM is enough for functional checks.

## Hardware Encoding and VMs

A VM usually exposes a virtual display (for example virtio-gpu) without a usable VA-API or NVENC encode device. QEMU guests are useful for CPU paths and protocol checks, not for proving hardware encoding works.

| Video path | How to test |
| --- | --- |
| H.264, OpenH264 CPU (`--video h264 --gpu cpu`, default) | QEMU VM or bare metal. Needs no graphics card and verifies the default software path; needs `libopenh264-dev` at build time. |
| H.264, VA-API (`--video h264 --gpu auto/vaapi`) | Bare metal with an Intel/AMD GPU, or a VM with GPU passthrough. A QEMU virtio-gpu guest normally fails with `HwUnavailable`; `--gpu auto` has no automatic fallback. |
| H.264, NVENC (`--video h264 --gpu auto/nvenc`) | Bare metal with an NVIDIA GPU and driver providing `libnvidia-encode.so.1`/`libcuda.so.1`; loaded dynamically at runtime. |
| VP9, libvpx CPU (`--video vp9`, optional) | QEMU VM or bare metal. Needs no graphics card; requires `libvpx-dev` at build time. |
| VP8, libvpx CPU (`--video vp8`, optional) | QEMU VM or bare metal. Needs no graphics card and verifies the lower-memory libvpx path. |

Without a graphics card in the host:

- Default `--video h264 --gpu cpu` runs entirely on the CPU through OpenH264, so it works without a GPU. `--video vp9` and `--video vp8` are optional libvpx paths.
- `--video h264 --gpu auto` fails when neither VA-API nor NVENC is available. It never falls back to OpenH264 automatically.
- `--video h264 --gpu vaapi` or `--gpu nvenc` fails encoder startup with a clear error.
- `--video vp9`/`--video vp8` work without a GPU when built with `libvpx-dev`.

## QEMU Test VMs

Keep one VM per distribution. All three use a bridged network so the guest gets a real address on your LAN and another device can open Zync without host port forwarding.

| VM | ISO | `libvirt` os-variant | Guest desktop |
| --- | --- | --- | --- |
| Ubuntu LTS | `ubuntu-24.04-desktop-amd64.iso` | `ubuntu24.04` | GNOME Wayland |
| Fedora Workstation | `Fedora-Workstation-Live-x86_64-*.iso` | `fedora-unknown` (or the current variant from `osinfo-query os`) | GNOME Wayland |
| Omarchy Linux | `omarchy-linux.iso` from [omarchy.org](https://omarchy.org) | `archlinux` | Hyprland Wayland |

### Prepare the Host and Bridge

On the Linux test host, install QEMU and libvirt tools:

```bash
sudo apt install qemu-system-x86 qemu-utils libvirt-daemon-system \
  virtinst virt-manager ovmf bridge-utils spice-vdagent
```

Check that KVM is available:

```bash
ls -l /dev/kvm
```

Create a host bridge on the NIC that carries your default route:

```bash
# Replace eth0 with the NIC from `ip route show default`.
# Run this locally, not over SSH: moving the NIC to the bridge drops the
# host connection briefly while NetworkManager brings br0 up.
sudo nmcli connection add type bridge ifname br0 con-name br0 \
  stp no ipv4.method auto
sudo nmcli connection add type ethernet ifname eth0 master br0 \
  con-name br0-eth0
sudo nmcli connection up br0
ip -4 addr show br0
```

Allow QEMU's bridge helper to attach guests to `br0`:

```bash
sudo mkdir -p /etc/qemu
echo "allow br0" | sudo tee /etc/qemu/bridge.conf

HELPER="$(command -v qemu-bridge-helper || find /usr/lib /usr/libexec -name qemu-bridge-helper 2>/dev/null | head -1)"
[ -n "$HELPER" ] && sudo chmod u+s "$HELPER"
```

If you already manage libvirt networking in virt-manager, add a bridged network that uses `br0` instead of running the `nmcli` commands. The `default` libvirt network is NAT, so outside devices cannot reach the guest through it.

### Create the VMs

These commands create the Ubuntu, Fedora, and Omarchy Linux guests with `--network bridge=br0,model=virtio`. Adjust the ISO filenames to match the images you downloaded. Pick the `--os-variant` reported by `osinfo-query os | grep -i <distro>` if your libosinfo is newer.

::: code-group

```bash [Fedora]
virt-install \
  --name zync-fedora \
  --memory 4096 \
  --vcpus 4 \
  --disk path="$HOME/vms/zync-fedora.qcow2",size=30,format=qcow2 \
  --cdrom "$HOME/isos/Fedora-Workstation-Live-x86_64-43-1.6.iso" \
  --os-variant fedora-unknown \
  --network bridge=br0,model=virtio \
  --graphics spice \
  --video virtio \
  --boot uefi
```

```bash [Ubuntu]
virt-install \
  --name zync-ubuntu \
  --memory 4096 \
  --vcpus 4 \
  --disk path="$HOME/vms/zync-ubuntu.qcow2",size=30,format=qcow2 \
  --cdrom "$HOME/isos/ubuntu-24.04-desktop-amd64.iso" \
  --os-variant ubuntu24.04 \
  --network bridge=br0,model=virtio \
  --graphics spice \
  --video virtio \
  --boot uefi
```

```bash [Omarchy Linux]
virt-install \
  --name zync-omarchy \
  --memory 8192 \
  --vcpus 4 \
  --disk path="$HOME/vms/zync-omarchy.qcow2",size=40,format=qcow2 \
  --cdrom "$HOME/isos/omarchy-linux.iso" \
  --os-variant archlinux \
  --network bridge=br0,model=virtio \
  --graphics spice \
  --video virtio \
  --boot uefi
```

:::

Alternatively, launch a guest directly with QEMU and no libvirt. The bridge is the only network backend; no `hostfwd` rules are needed:

```bash
qemu-system-x86_64 \
  -name zync-ubuntu \
  -enable-kvm -cpu host -machine q35 -smp 4 -m 4096 \
  -drive file="$HOME/vms/zync-ubuntu.qcow2",if=virtio,format=qcow2 \
  -cdrom "$HOME/isos/ubuntu-24.04-desktop-amd64.iso" \
  -boot d \
  -netdev bridge,id=net0,br=br0 \
  -device virtio-net-pci,netdev=net0 \
  -device virtio-vga-gl \
  -display gtk,gl=on \
  -bios /usr/share/OVMF/OVMF_CODE_4M.fd
```

Remove `-cdrom` and `-boot d` after the guest is installed. If the host's OVMF path differs, point `-bios` at the installed `OVMF_CODE_4M.fd`. When host GL is unavailable, drop `gl=on` or use `-display gtk`; GNOME falls back to llvmpipe software rendering, which is fine for correctness tests. Enable 3D acceleration in virt-manager when the host supports it.

### Prepare the Guest

Install Zig 0.17.0 inside each guest, copy or clone the Zync checkout to `~/zync`, then install the desktop and build dependencies:

::: code-group

```bash [Fedora]
sudo dnf install -y git curl mkcert \
  pipewire-devel pam-devel openssl-devel libvpx-devel openh264-devel \
  libva-devel turbojpeg-devel \
  xdg-desktop-portal-gnome gnome-shell-extension-appindicator

cd ~/zync
ZYNC_DEV_LIB_DIR=/usr/lib64 \
  zig build -Doptimize=ReleaseFast
```

```bash [Ubuntu]
sudo apt-get update
sudo apt-get install -y git curl mkcert \
  libpipewire-0.3-dev libspa-0.2-dev libpam0g-dev \
  libssl-dev libvpx-dev libopenh264-dev libva-dev libturbojpeg0-dev \
  xdg-desktop-portal-gnome gnome-shell-extension-appindicator

cd ~/zync
zig build -Doptimize=ReleaseFast
```

```bash [Omarchy Linux]
# Omarchy is Arch-based and uses the Hyprland portal, not GNOME.
sudo pacman -S --needed git curl mkcert \
  pipewire libpam openssl libvpx openh264 libva libjpeg-turbo \
  xdg-desktop-portal-hyprland

cd ~/zync
ZYNC_DEV_LIB_DIR=/usr/lib \
  zig build -Doptimize=ReleaseFast
```

:::

Ubuntu and Fedora need a GNOME Wayland session at login. Omarchy boots Hyprland; its portal backend is `xdg-desktop-portal-hyprland`, and the GNOME service/tray checks do not apply there.

Create the certificate with the guest's bridged LAN address and start Zync inside the graphical session:

```bash
IP="$(hostname -I | awk '{print $1}')"
mkdir -p ~/.config/zync
mkcert -install
mkcert -cert-file ~/.config/zync/zync.pem \
       -key-file ~/.config/zync/zync-key.pem \
       "$IP" localhost 127.0.0.1
./zig-out/bin/zync
```

### Access From Outside the Guest

Because `br0` puts the guest on your LAN, it gets an address from the same DHCP server as the host. To test Zync from another device:

1. Find the guest address inside the VM with `ip -4 -br addr show`.
2. Make sure the certificate above includes that address (it is `$IP` in the command).
3. Copy the mkcert root CA from the guest (`mkcert -CAROOT` on the guest, then import `rootCA.pem` on the client device).
4. Open the firewall port in the guest if a firewall is active:
   - Ubuntu: `sudo ufw allow 7731/tcp`
   - Fedora: `sudo firewall-cmd --add-port=7731/tcp --permanent && sudo firewall-cmd --reload`
   - Omarchy/Arch: check with `sudo ufw status` or `sudo firewall-cmd --state` and allow `7731/tcp` if enabled.
5. From the host, a phone, or another laptop on the same LAN, open `https://<guest-lan-ip>:7731` and sign in with the guest account password.

If a device cannot reach the guest, check that `br0` has an address with `ip -4 addr show br0`, that the guest's NIC is attached with `ip link show master br0`, and that the guest receives a route with `ip route` inside the VM. The old libvirt `default` network and QEMU user-mode networking (`-netdev user`) are NAT-only and are not reachable from outside devices without `hostfwd`; use them only as a local fallback.

## Repeatable Test Workflow

1. Install one base image per distribution: Ubuntu, Fedora, Omarchy Linux, Debian, Mint, or Arch.
2. Install the desktop, build dependencies, and test tools.
3. Update the image and create a clean snapshot.
4. Clone a new qcow2 overlay for each test run.
5. Copy the checkout into the guest, or mount it read-only and build in the guest.
6. Build, test, and package inside the guest. A package built on Debian trixie or Ubuntu carries that release's package dependencies.
7. Run the browser test from another LAN device through the bridged guest address, with the guest's mkcert root CA trusted on the client.
8. Use SPICE/VNC and a tool such as `vncdotool` for the GNOME portal dialog, tray menu, and notification.

## Smoke Checks

Run these checks in every guest after the build passes:

| Area | Check |
| --- | --- |
| Build | `zig build`, `zig build test`, and `zig build test -Doptimize=ReleaseSafe` pass. Fedora/Arch need the `ZYNC_DEV_LIB_DIR` override from above. |
| Packaging | On Ubuntu/Debian, `scripts/build-deb.sh` builds a package with the guest's runtime dependencies; release `.deb` packages for amd64/arm64 can also be installed with `docs/public/install.sh`. Fedora RPM and Arch packages are not implemented yet. |
| Service | The user unit starts at graphical login after logout or reboot. `systemctl --user is-active zync.service` returns `active`. |
| Logs | `journalctl --user -u zync.service -b` shows the expected encoder line: `cpu (openh264)` by default, `vaapi (gpu)` / `nvenc (gpu)` when hardware H.264 is explicitly selected, or `vp9 (libvpx)` / `vp8 (libvpx)` with `--video vp9` / `--video vp8`. |
| Tray | The **Zync** icon appears in the top bar. **Open in browser** works and **Quit Zync** stops the service. |
| Notification | The startup notification shows `Zync is running` and the LAN URL. |
| Portal | First start shows the sharing dialog (GNOME on Ubuntu/Fedora/Debian; Hyprland portal on Omarchy). Restarting reuses the restore token without a second dialog. |
| Browser | From another LAN device over the guest's bridged IP: login, video, keyboard, mouse, wheel, logout, and a forced keyframe recovery work. |
| Shutdown | `Quit Zync`, `SIGTERM`, and logout close the portal session cleanly. |
| Uninstall | `sudo apt remove zync` stops user services and removes the global enable symlink and service unit. `sudo zync-remove` (or `sudo scripts/remove.sh`) also removes `~/.config/zync` (cert/key/restore token), per-user units, and the user icon. |

## Current Cross-Distro Blockers

These are implementation gaps, not test instructions. Fix them before claiming support for a distribution:

1. **PAM service name is fixed to `cockpit`.** `src/auth/pam.zig` starts PAM service `cockpit`, which comes from `cockpit-ws`. Fresh Ubuntu, Mint, Arch, Fedora, and Omarchy installs often do not have it. Ship a `/etc/pam.d/zync` file and switch the service name to `zync`. Use the distribution's PAM include for the stack.
2. **`build.zig` defaults to Debian/Ubuntu multiarch paths.** It defaults to `/usr/lib/x86_64-linux-gnu` or `/usr/lib/aarch64-linux-gnu` by target architecture. Fedora and Arch use `/usr/lib64` or `/usr/lib` and `/usr/include`. The environment overrides above work; auto-detect those paths when the Debian defaults are absent.
3. **The `.deb` is release-specific.** `scripts/build-deb.sh` derives `Depends` from the build machine. The release workflow builds amd64 and arm64 packages on Ubuntu runners; build the package inside each Ubuntu or Debian release you need to support. There is no Fedora RPM or Arch package script yet.
4. **Linux Mint default editions are not GNOME.** Cinnamon, MATE, and XFCE do not provide the GNOME portal backend that Zync needs. Support Mint only in a GNOME session, or add a separate backend.
5. **Tray extension names differ.** Debian, Ubuntu, and Fedora use `gnome-shell-extension-appindicator`. Check the Arch package or AUR entry before documenting it. Omarchy uses Hyprland's own tray/bar support, not the GNOME extension.
6. **The Mutter backport is optional.** Test stock GNOME on each distribution. GNOME 48.7 needs the backport for smooth capture; GNOME 51.2 and newer have the upstream fix.
7. **Omarchy has no GNOME portal backend.** Zync creates one combined RemoteDesktop + ScreenCast portal session and expects GNOME semantics. `xdg-desktop-portal-hyprland` must provide both capabilities for Omarchy to work; test it in the QEMU VM and treat missing RemoteDesktop support as a blocker rather than a regression.

## See Also

- [Guide](./guide.md) — first-use setup.
- [Operations](./operations.md) — packages, services, and troubleshooting.
- [Roadmap](./roadmap.md) — next cross-distro tasks.
- [macOS](./macos.md) — browser client and server support.
