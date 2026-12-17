---
title: Testing on VMs
description: "Test Zync across Debian, Ubuntu, Linux Mint, and Arch Linux GNOME Wayland VMs: QEMU setup, dependency differences, and verification checklist."
---

# Testing on VMs and Other Linux Distributions

Zync runs inside a GNOME Wayland session. Test changes in a full GNOME desktop VM on every supported distribution before calling a release done.

## What / Why

We target Debian, Ubuntu, Linux Mint with GNOME, and Arch Linux. 

Each distribution ships different GNOME versions, package names, library paths, PAM configuration, and systemd unit placement. 

A build that works on Debian trixie is not proof that another distribution works.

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
| Debian 13 trixie | GNOME Wayland, GNOME 48.7 | Reference platform. Stock Mutter hits the frame-limiter bug; test both stock and the documented backport. |
| Ubuntu LTS | GNOME Wayland | Build the `.deb` inside the Ubuntu release. Do not assume a Debian `.deb` installs because package versions and sonames differ. |
| Linux Mint | GNOME session only | Default Cinnamon, MATE, and XFCE sessions do not provide the GNOME ScreenCast/RemoteDesktop portal stack. Mark them unsupported or install a GNOME session for the test. |
| Arch Linux | GNOME Wayland | Rolling GNOME version and non-multiarch library paths. Test with stock packages. |
| Optional: Fedora | GNOME Wayland | Useful before adding RPM packaging. |

> [!WARNING]
> Do not judge 60 fps smoothness or GPU CPU usage inside a software-rendered VM. Use bare metal or GPU passthrough for performance checks. A VM is enough for functional checks.

## Prepare the Host

On the Linux test host, install QEMU and libvirt tools:

```bash
sudo apt install qemu-system-x86 qemu-utils libvirt-daemon-system \
  virtinst virt-manager ovmf spice-vdagent
```

Check that KVM is available:

```bash
ls -l /dev/kvm
```

Use KVM acceleration and a virtio GPU. Create the VM with `virt-install`:

```bash
virt-install \
  --name zync-debian13 \
  --memory 4096 \
  --vcpus 4 \
  --disk size=30,format=qcow2 \
  --cdrom ~/isos/debian-13-amd64-netinst.iso \
  --os-variant debian13 \
  --network network=default,model=virtio \
  --graphics spice \
  --video virtio \
  --boot uefi
```

Enable 3D acceleration in virt-manager when the host supports it. If the host cannot provide virtual 3D acceleration, GNOME uses llvmpipe software rendering. That is fine for correctness tests.

Install the guest desktop and tools:

1. Use a GNOME Wayland session during installation and login.
2. Install `pipewire`, `wireplumber`, `xdg-desktop-portal-gnome`, and the distribution's AppIndicator extension package.
3. Install the build packages from the distribution repositories.
4. Create the mkcert certificate for the guest address and `localhost`/`127.0.0.1`.

## Repeatable Test Workflow

1. Install one base image per distribution.
2. Install the desktop, build dependencies, and test tools.
3. Update the image and create a clean snapshot.
4. Clone a new qcow2 overlay for each test run.
5. Copy the checkout into the guest, or mount it read-only and build in the guest.
6. Build, test, and package inside the guest. A package built on Debian trixie carries Debian package dependencies.
7. Run the browser test from the guest or from the host after trusting the guest certificate.

Use user-mode networking to expose SSH and the Zync port:

```text
-netdev user,id=n0,hostfwd=tcp:127.0.0.1:2222-:22,hostfwd=tcp:127.0.0.1:17731-:7731
```

Run scripted checks over SSH. Use SPICE/VNC and a tool such as `vncdotool` for the GNOME portal dialog, tray menu, and notification.

## Smoke Checks

Run these checks in every guest after the build passes:

| Area | Check |
| --- | --- |
| Build | `zig build`, `zig build test`, and `zig build test -Doptimize=ReleaseSafe` pass. |
| Packaging | `scripts/build-deb.sh` builds a package with the guest's runtime dependencies. |
| Service | The user unit starts at graphical login after logout or reboot. `systemctl --user is-active zync.service` returns `active`. |
| Logs | `journalctl --user -u zync.service -b` shows the expected encoder line: `vaapi (gpu)`, `nvenc (gpu)`, or `cpu (x264)`. |
| Tray | The **Zync** icon appears in the top bar. **Open in browser** works and **Quit Zync** stops the service. |
| Notification | The startup notification shows `Zync is running` and the LAN URL. |
| Portal | First start shows the GNOME sharing dialog. Restarting reuses the restore token without a second dialog. |
| Browser | Login, video, keyboard, mouse, wheel, logout, and a forced keyframe recovery work. |
| Shutdown | `Quit Zync`, `SIGTERM`, and logout close the portal session cleanly. |
| Uninstall | Removing the package removes the global enable symlink and service unit. |

## Current Cross-Distro Blockers

These are implementation gaps, not test instructions. Fix them before claiming support for a distribution:

1. **PAM service name is fixed to `cockpit`.** `src/auth/pam.zig` starts PAM service `cockpit`, which comes from `cockpit-ws`. Fresh Ubuntu, Mint, and Arch installs often do not have it. Ship a `/etc/pam.d/zync` file and switch the service name to `zync`. Use the distribution's PAM include for the stack.
2. **`build.zig` assumes Debian multiarch paths.** The defaults use `/usr/lib/x86_64-linux-gnu` and `/usr/include/x86_64-linux-gnu`. Arch uses `/usr/lib` and `/usr/include`. Auto-detect those paths when the Debian paths are absent.
3. **The `.deb` is host-specific.** `scripts/build-deb.sh` derives `Depends` from the build machine. Build the package inside each Ubuntu release and each Debian release.
4. **Linux Mint default editions are not GNOME.** Cinnamon, MATE, and XFCE do not provide the GNOME portal backend that Zync needs. Support Mint only in a GNOME session, or add a separate backend.
5. **Tray extension names differ.** Debian and Ubuntu use `gnome-shell-extension-appindicator`. Check the Arch package or AUR entry before documenting it.
6. **The Mutter backport is optional.** Test stock GNOME on each distribution. GNOME 48.7 needs the backport for smooth capture; GNOME 51.2 and newer have the upstream fix.

## See Also

- [Guide](./guide.md) — first-use setup.
- [Operations](./operations.md) — packages, services, and troubleshooting.
- [Roadmap](./roadmap.md) — next cross-distro tasks.
- [macOS](./macos.md) — browser client and server support.
