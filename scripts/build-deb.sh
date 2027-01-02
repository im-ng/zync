#!/usr/bin/env bash
# Build an installable Debian package for Zync without debhelper. The package
# installs the binary, tray icon, systemd user unit, and the global enable
# symlink that starts the service at graphical login.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="$(sed -n 's/^[[:space:]]*\.version = "\([^"]*\)".*/\1/p' "$ROOT/build.zig.zon" | head -1)"
VERSION="${VERSION:-0.2.0}"
ARCH="$(dpkg --print-architecture)"
OUT_DIR="${ZYNC_DEB_DIR:-$ROOT/dist}"
SKIP_BUILD=0

usage() {
  cat <<'EOF'
Usage: scripts/build-deb.sh [--no-build] [--output DIR]

Build dist/zync_<version>-1_<arch>.deb.

Options:
  --no-build   Use the existing zig-out/bin/zync instead of rebuilding.
  --output DIR Write the .deb to DIR (default dist/).
  -h, --help   Show this help.
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --no-build)
      SKIP_BUILD=1
      shift
      ;;
    --output)
      if [ "$#" -lt 2 ]; then
        echo "build-deb: --output needs a directory" >&2
        exit 1
      fi
      OUT_DIR="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "build-deb: unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if [ "$SKIP_BUILD" -eq 0 ]; then
  echo "build-deb: building zync (ReleaseFast)"
  cd "$ROOT"
  zig build -Doptimize=ReleaseFast
fi

BIN="$ROOT/zig-out/bin/zync"
if [ ! -x "$BIN" ]; then
  echo "build-deb: missing $BIN" >&2
  exit 1
fi

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
chmod 0755 "$STAGE"

install -D -m 0755 "$BIN" "$STAGE/usr/bin/zync"
install -D -m 0644 "$ROOT/src/web/zync.png" \
  "$STAGE/usr/share/icons/hicolor/128x128/apps/zync.png"
install -D -m 0644 "$ROOT/packaging/systemd/zync.service" \
  "$STAGE/usr/lib/systemd/user/zync.service"
install -D -m 0644 "$ROOT/packaging/prelogin/zync-prelogin.service" \
  "$STAGE/etc/systemd/system/zync-prelogin.service"
install -D -m 0755 "$ROOT/packaging/prelogin/zync-prelogin-greeter" \
  "$STAGE/usr/libexec/zync-prelogin-greeter"
install -D -m 0755 "$ROOT/packaging/prelogin/zync-prelogin-user" \
  "$STAGE/usr/libexec/zync-prelogin-user"
install -D -m 0755 "$ROOT/packaging/prelogin/zync-prelogin-trigger" \
  "$STAGE/usr/libexec/zync-prelogin-trigger"
install -D -m 0755 "$ROOT/packaging/prelogin/zync-service-check" \
  "$STAGE/usr/libexec/zync-service-check"
install -D -m 0644 "$ROOT/packaging/prelogin/org.zync.Prelogin.desktop" \
  "$STAGE/usr/share/gdm/greeter/autostart/org.zync.Prelogin.desktop"
install -D -m 0644 "$ROOT/packaging/prelogin/org.zync.PreloginUser.desktop" \
  "$STAGE/etc/xdg/autostart/org.zync.PreloginUser.desktop"
install -D -m 0644 "$ROOT/packaging/prelogin/org.zync.prelogin.conf" \
  "$STAGE/etc/dbus-1/system.d/org.zync.prelogin.conf"
install -d -m 0755 "$STAGE/usr/share/zync/prelogin"
install -m 0755 "$ROOT/packaging/prelogin/zync-prelogin-greeter" \
  "$STAGE/usr/share/zync/prelogin/zync-prelogin-greeter"
install -m 0755 "$ROOT/packaging/prelogin/zync-prelogin-user" \
  "$STAGE/usr/share/zync/prelogin/zync-prelogin-user"
install -m 0755 "$ROOT/packaging/prelogin/zync-prelogin-trigger" \
  "$STAGE/usr/share/zync/prelogin/zync-prelogin-trigger"
install -m 0755 "$ROOT/packaging/prelogin/zync-service-check" \
  "$STAGE/usr/share/zync/prelogin/zync-service-check"
install -m 0644 "$ROOT/packaging/prelogin/zync-prelogin.service" \
  "$STAGE/usr/share/zync/prelogin/zync-prelogin.service"
install -m 0644 "$ROOT/packaging/prelogin/org.zync.Prelogin.desktop" \
  "$STAGE/usr/share/zync/prelogin/org.zync.Prelogin.desktop"
install -m 0644 "$ROOT/packaging/prelogin/org.zync.PreloginUser.desktop" \
  "$STAGE/usr/share/zync/prelogin/org.zync.PreloginUser.desktop"
install -m 0644 "$ROOT/packaging/prelogin/org.zync.prelogin.conf" \
  "$STAGE/usr/share/zync/prelogin/org.zync.prelogin.conf"
install -D -m 0755 "$ROOT/scripts/setup-prelogin.sh" \
  "$STAGE/usr/sbin/zync-prelogin-setup"
install -D -m 0644 "$ROOT/packaging/debian/copyright" \
  "$STAGE/usr/share/doc/zync/copyright"
install -D -m 0644 "$ROOT/LICENSE" \
  "$STAGE/usr/share/doc/zync/LICENSE"
install -D -m 0644 "$ROOT/THIRD_PARTY_NOTICES.md" \
  "$STAGE/usr/share/doc/zync/third-party-notices.md"
install -D -m 0755 "$ROOT/scripts/remove.sh" \
  "$STAGE/usr/bin/zync-remove"

# Global user-unit enable: systemd starts zync with graphical-session.target
# for every user on the machine. Equivalent to `systemctl --global enable`.
mkdir -p "$STAGE/etc/systemd/user/graphical-session.target.wants"
ln -s /usr/lib/systemd/user/zync.service \
  "$STAGE/etc/systemd/user/graphical-session.target.wants/zync.service"

# Derive runtime library dependencies from the direct NEEDED entries only;
# ldd also lists transitive libraries that dpkg resolves through these.
DEPENDS_PKGS=()
while IFS= read -r SONAME; do
  [ -n "$SONAME" ] || continue
  PATH_LIB="$(ldd "$BIN" | awk -v s="$SONAME" '$1==s {print $3; exit}')"
  [ -n "$PATH_LIB" ] && [ -e "$PATH_LIB" ] || continue
  REAL="$(readlink -f "$PATH_LIB")"
  PKG="$(dpkg -S "$REAL" 2>/dev/null | head -1 | cut -d: -f1 | cut -d, -f1)"
  if [ -z "$PKG" ]; then
    case "$SONAME" in
      libturbojpeg.so.0*) PKG="libturbojpeg0" ;;
      *) continue ;;
    esac
  fi
  case " ${DEPENDS_PKGS[*]} " in
    *" $PKG "*) ;;
    *) DEPENDS_PKGS+=("$PKG") ;;
  esac
done < <(readelf -d "$BIN" | sed -n 's/.*Shared library: \[\(.*\)\]/\1/p' | sort -u)
DEPENDS=""
for PKG in "${DEPENDS_PKGS[@]}"; do
  DEPENDS="${DEPENDS:+$DEPENDS, }$PKG"
done
if [ -z "$DEPENDS" ]; then
  echo "build-deb: could not determine runtime dependencies" >&2
  exit 1
fi
if ! command -v dpkg-deb >/dev/null 2>&1; then
  echo "build-deb: dpkg-deb is required" >&2
  exit 1
fi

INSTALLED_SIZE="$(du -sk "$STAGE/usr" | cut -f1)"
mkdir -p "$STAGE/DEBIAN"
cat > "$STAGE/DEBIAN/control" <<EOF
Package: zync
Version: ${VERSION}-1
Section: net
Priority: optional
Architecture: ${ARCH}
Maintainer: Zync contributors <zync@localhost>
Installed-Size: ${INSTALLED_SIZE}
Depends: ${DEPENDS}, wl-clipboard
Recommends: gnome-shell-extension-appindicator
Homepage: https://github.com/im-ng/zync
Description: Stream and control a GNOME Wayland desktop in a browser
 Zync is a local remote desktop server for the GNOME Wayland desktop.
 It streams the screen through GNOME portals and PipeWire to a browser on
 the LAN with keyboard and mouse control, plus a tray icon and a systemd
 user service that starts at graphical login.
EOF

cat > "$STAGE/DEBIAN/postinst" <<'EOF'
#!/bin/sh
set -e
if [ "$1" = configure ]; then
  if ! getent passwd zync-prelogin >/dev/null 2>&1; then
    useradd --system --no-create-home --home-dir / --shell /usr/sbin/nologin zync-prelogin || true
  fi
  if command -v gtk-update-icon-cache >/dev/null 2>&1; then
    gtk-update-icon-cache -q -t /usr/share/icons/hicolor || :
  fi
  systemctl daemon-reload >/dev/null 2>&1 || true
  systemctl reload dbus.service >/dev/null 2>&1 || true
  if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != root ] &&
     command -v runuser >/dev/null 2>&1; then
    uid="$(id -u "$SUDO_USER")"
    if [ -S "/run/user/$uid/bus" ]; then
      runuser -u "$SUDO_USER" -- env \
        XDG_RUNTIME_DIR="/run/user/$uid" \
        DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" \
        systemctl --user daemon-reload || :
    fi
  fi
fi
EOF
chmod 0755 "$STAGE/DEBIAN/postinst"
install -m 0755 "$ROOT/packaging/debian/prerm" "$STAGE/DEBIAN/prerm"
install -m 0755 "$ROOT/packaging/debian/postrm" "$STAGE/DEBIAN/postrm"

mkdir -p "$OUT_DIR"
DEB="$OUT_DIR/zync_${VERSION}-1_${ARCH}.deb"
dpkg-deb --root-owner-group --build "$STAGE" "$DEB" >/dev/null
echo "build-deb: wrote $DEB"
