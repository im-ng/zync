#!/usr/bin/env bash
# Install Zync's system libraries, make sure Zig 0.17.0 is available, build
# Zync in ReleaseFast, and install the binary into PREFIX (default ~/.local/bin).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ZIG_VERSION="0.17.0"
PREFIX="${PREFIX:-$HOME/.local/bin}"
DEPS_ONLY=0

usage() {
  cat <<'EOF'
Usage: scripts/install.sh [--deps-only] [--prefix DIR]

Install system libraries, Zig 0.17.0, and the zync binary.

Options:
  --deps-only   Install libraries and Zig, then stop before building.
  --prefix DIR  Install the zync binary in DIR (default ~/.local/bin).
  -h, --help    Show this help.
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --deps-only)
      DEPS_ONLY=1
      shift
      ;;
    --prefix)
      if [ "$#" -lt 2 ]; then
        echo "install: --prefix needs a directory" >&2
        exit 1
      fi
      PREFIX="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "install: unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if ! command -v apt-get >/dev/null 2>&1; then
  cat >&2 <<'EOF'
install: this script supports Debian/Ubuntu package names.
Install these packages manually, then run the build:
  libpipewire-0.3-dev libspa-0.2-dev libpam0g-dev libssl-dev libx264-dev
EOF
  exit 1
fi

if [ "$(id -u)" -eq 0 ]; then
  SUDO=()
elif command -v sudo >/dev/null 2>&1; then
  SUDO=(sudo)
else
  echo "install: need root or sudo to install packages" >&2
  exit 1
fi

echo "install: installing system libraries"
"${SUDO[@]}" apt-get update
"${SUDO[@]}" apt-get install -y \
  libpipewire-0.3-dev libspa-0.2-dev \
  libpam0g-dev libssl-dev libx264-dev \
  libavcodec-dev libavutil-dev libswscale-dev libva-dev \
  libturbojpeg0-dev \
  ca-certificates curl xz-utils

if ! command -v mkcert >/dev/null 2>&1; then
  if ! "${SUDO[@]}" apt-get install -y mkcert; then
    echo "install: mkcert is not in apt; install it manually before creating the certificate" >&2
  fi
fi

ZIG_BIN=""
if command -v zig >/dev/null 2>&1 && [ "$(zig version)" = "$ZIG_VERSION" ]; then
  ZIG_BIN="$(command -v zig)"
else
  case "$(uname -m)" in
    x86_64) ZIG_ARCH="x86_64" ;;
    aarch64|arm64) ZIG_ARCH="aarch64" ;;
    *)
      echo "install: no Zig ${ZIG_VERSION} download for architecture $(uname -m)" >&2
      exit 1
      ;;
  esac
  ZIG_DIR="$HOME/.local/zig-${ZIG_ARCH}-linux-${ZIG_VERSION}"
  if [ ! -x "$ZIG_DIR/zig" ]; then
    echo "install: downloading Zig ${ZIG_VERSION}"
    ZIG_TMP="$(mktemp -d)"
    trap 'rm -rf "$ZIG_TMP"' EXIT
    ZIG_URL="https://ziglang.org/download/${ZIG_VERSION}/zig-${ZIG_ARCH}-linux-${ZIG_VERSION}.tar.xz"
    curl -fL "$ZIG_URL" -o "$ZIG_TMP/zig.tar.xz"
    mkdir -p "$HOME/.local"
    tar -xf "$ZIG_TMP/zig.tar.xz" -C "$HOME/.local"
    rm -rf "$ZIG_TMP"
    trap - EXIT
  fi
  ZIG_BIN="$ZIG_DIR/zig"
  mkdir -p "$PREFIX"
  cat > "$PREFIX/zig" <<EOF
#!/usr/bin/env bash
exec "$ZIG_DIR/zig" "\$@"
EOF
  chmod 0755 "$PREFIX/zig"
fi
"$ZIG_BIN" version

if [ "$DEPS_ONLY" -eq 1 ]; then
  echo "install: libraries and Zig are ready"
  exit 0
fi

echo "install: building zync (ReleaseFast)"
cd "$ROOT"
"$ZIG_BIN" build -Doptimize=ReleaseFast

echo "install: installing zync to $PREFIX"
mkdir -p "$PREFIX"
install -m 0755 "$ROOT/zig-out/bin/zync" "$PREFIX/zync"

echo "install: installing tray icon"
ICON_DIR="$HOME/.local/share/icons/hicolor/128x128/apps"
mkdir -p "$ICON_DIR"
install -m 0644 "$ROOT/src/web/zync.png" "$ICON_DIR/zync.png"

if command -v systemctl >/dev/null 2>&1; then
  echo "install: installing systemd user service"
  UNIT_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
  mkdir -p "$UNIT_DIR"
  cat > "$UNIT_DIR/zync.service" <<EOF
[Unit]
Description=Zync desktop sharing
After=graphical-session.target
PartOf=graphical-session.target

[Service]
Type=simple
ExecStart=$PREFIX/zync
Restart=on-failure
RestartSec=2

[Install]
WantedBy=graphical-session.target
EOF
  if systemctl --user daemon-reload >/dev/null 2>&1; then
    if ! systemctl --user enable --now zync.service >/dev/null 2>&1; then
      echo "install: could not start service now; it will start at next graphical login" >&2
    fi
  else
    mkdir -p "$UNIT_DIR/graphical-session.target.wants"
    ln -sfn "$UNIT_DIR/zync.service" \
      "$UNIT_DIR/graphical-session.target.wants/zync.service"
    echo "install: user session not running; service enabled for next login"
  fi
fi

cat <<EOF
install: done

Next steps:
  1. Add $PREFIX to PATH if it is not already there.
  2. Create the HTTPS certificate with mkcert. Replace 192.168.1.50 with this machine's LAN address.
       mkdir -p ~/.config/zync
       mkcert -install
       mkcert -cert-file ~/.config/zync/zync.pem -key-file ~/.config/zync/zync-key.pem 192.168.1.50 localhost 127.0.0.1
  3. Log out and back in (or run: systemctl --user start zync) so the service and tray icon start.
  4. Open https://<LAN-IP>:7731 in a browser and approve the portal dialog.
EOF
