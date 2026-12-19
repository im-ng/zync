#!/bin/sh
# Enable experimental Zync pre-login support for GDM + GNOME Wayland.
#
# Usage:
#   sudo scripts/setup-prelogin.sh [--password-stdin] [options]
#   sudo zync-prelogin-setup [--password-stdin] [options]
#   sudo scripts/setup-prelogin.sh --uninstall
#
# Options:
#   --interface NAME       WireGuard interface name used only in guidance (default wg0)
#   --listen ADDRESS       Address Zync pre-login listens on (default 0.0.0.0)
#   --port PORT            Port (default 7731)
#   --cert FILE            Source TLS certificate (default $SUDO_USER ~/.config/zync/zync.pem)
#   --key FILE             Source TLS private key (default $SUDO_USER ~/.config/zync/zync-key.pem)
#   --user NAME            Copy a missing user cert/key into this account (default $SUDO_USER)
#   --width N              Capture width (default 1920)
#   --height N             Capture height (default 1080)
#   --binary FILE          Zync binary to install as /usr/bin/zync
#   --password-stdin       Read the pre-login passkey from stdin once
#   --uninstall            Remove installed pre-login configuration and service
set -u

if [ "$(id -u)" -ne 0 ]; then
  echo "run with sudo" >&2
  exit 1
fi

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
REPO_DIR=$(dirname "$SCRIPT_DIR")
if [ -d "$REPO_DIR/packaging/prelogin" ]; then
  TEMPLATE_DIR="$REPO_DIR/packaging/prelogin"
else
  TEMPLATE_DIR=/usr/share/zync/prelogin
fi

INTERFACE=wg0
LISTEN=0.0.0.0
PORT=7731
CERT=""
KEY=""
TARGET_USER="${SUDO_USER:-}"
WIDTH=1920
HEIGHT=1080
BINARY=""
PASSWORD_STDIN=0
UNINSTALL=0

while [ "$#" -gt 0 ]; do
  case "$1" in
    --interface) INTERFACE="${2:-}"; shift 2 ;;
    --listen) LISTEN="${2:-}"; shift 2 ;;
    --port) PORT="${2:-}"; shift 2 ;;
    --cert) CERT="${2:-}"; shift 2 ;;
    --key) KEY="${2:-}"; shift 2 ;;
    --user) TARGET_USER="${2:-}"; shift 2 ;;
    --width) WIDTH="${2:-}"; shift 2 ;;
    --height) HEIGHT="${2:-}"; shift 2 ;;
    --binary) BINARY="${2:-}"; shift 2 ;;
    --password-stdin) PASSWORD_STDIN=1; shift ;;
    --uninstall) UNINSTALL=1; shift ;;
    -h|--help)
      sed -n '2,24p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

GDM_USER=""
for candidate in Debian-gdm gdm; do
  if getent passwd "$candidate" >/dev/null 2>&1; then
    GDM_USER=$candidate
    break
  fi
done

PACKAGED=0
if command -v dpkg-query >/dev/null 2>&1 &&
   dpkg-query -W -f='${Status}' zync 2>/dev/null | grep -q 'install ok installed'; then
  PACKAGED=1
fi

if [ "$UNINSTALL" -eq 1 ]; then
  systemctl disable --now zync-prelogin.service >/dev/null 2>&1 || true
  pkill -f '/usr/bin/zync prelogin-greeter' >/dev/null 2>&1 || true
  pkill -f '/usr/bin/zync prelogin-user' >/dev/null 2>&1 || true
  rm -f /etc/zync/prelogin.conf
  rm -rf /etc/zync/prelogin
  if [ "$PACKAGED" -eq 0 ]; then
    rm -f /etc/systemd/system/zync-prelogin.service \
      /usr/libexec/zync-prelogin-trigger \
      /usr/libexec/zync-prelogin-greeter \
      /usr/libexec/zync-prelogin-user \
      /usr/libexec/zync-service-check \
      /etc/dbus-1/system.d/org.zync.prelogin.conf \
      /usr/share/gdm/greeter/autostart/org.zync.Prelogin.desktop \
      /etc/xdg/autostart/org.zync.PreloginUser.desktop
  fi
  systemctl daemon-reload >/dev/null 2>&1 || true
  systemctl reload dbus.service >/dev/null 2>&1 || true
  if getent passwd zync-prelogin >/dev/null 2>&1; then
    userdel zync-prelogin >/dev/null 2>&1 || true
  fi
  echo "Removed Zync pre-login configuration and service."
  if [ "$PACKAGED" -eq 1 ]; then
    echo "Package-owned files remain until 'sudo apt remove zync'."
  fi
  exit 0
fi

if [ -z "$GDM_USER" ]; then
  echo "could not find the GDM user (expected Debian-gdm or gdm)" >&2
  exit 1
fi
if [ ! -d "$TEMPLATE_DIR" ]; then
  echo "pre-login templates not found: $TEMPLATE_DIR" >&2
  exit 1
fi

if [ -z "$BINARY" ]; then
  if [ -x "$REPO_DIR/zig-out/bin/zync" ] && [ -d "$REPO_DIR/packaging/prelogin" ]; then
    BINARY="$REPO_DIR/zig-out/bin/zync"
  elif [ -x /usr/bin/zync ]; then
    BINARY=/usr/bin/zync
  else
    echo "zync binary not found; build with 'zig build -Doptimize=ReleaseFast' or pass --binary FILE" >&2
    exit 1
  fi
fi
if [ ! -x "$BINARY" ]; then
  echo "zync binary is not executable: $BINARY" >&2
  exit 1
fi

if [ -z "$CERT" ] || [ -z "$KEY" ]; then
  if [ -n "${SUDO_USER:-}" ]; then
    SRC_HOME=$(getent passwd "$SUDO_USER" | cut -d: -f6)
  else
    SRC_HOME="$HOME"
  fi
  CERT="${CERT:-$SRC_HOME/.config/zync/zync.pem}"
  KEY="${KEY:-$SRC_HOME/.config/zync/zync-key.pem}"
fi
if [ ! -f "$CERT" ] || [ ! -f "$KEY" ]; then
  echo "TLS certificate/key not found: $CERT / $KEY" >&2
  echo "Create them with mkcert first, or pass --cert and --key." >&2
  exit 1
fi

if [ "$PASSWORD_STDIN" -eq 1 ]; then
  IFS= read -r PASSWORD || true
else
  printf 'Pre-login passkey (not your Linux password): ' >&2
  if command -v stty >/dev/null 2>&1; then
    stty -echo
  fi
  IFS= read -r PASSWORD || true
  if command -v stty >/dev/null 2>&1; then
    stty echo
  fi
  printf '\n' >&2
  printf 'Repeat pre-login passkey: ' >&2
  if command -v stty >/dev/null 2>&1; then
    stty -echo
  fi
  IFS= read -r PASSWORD_CONFIRM || true
  if command -v stty >/dev/null 2>&1; then
    stty echo
  fi
  printf '\n' >&2
  if [ "$PASSWORD" != "$PASSWORD_CONFIRM" ]; then
    echo "pre-login passkeys do not match" >&2
    exit 1
  fi
  unset PASSWORD_CONFIRM
fi
if [ -z "$PASSWORD" ]; then
  echo "pre-login passkey must not be empty" >&2
  exit 1
fi

case "$PORT" in ''|*[!0-9]*) echo "invalid port: $PORT" >&2; exit 2 ;; esac
if [ "$PORT" -lt 1 ] || [ "$PORT" -gt 65535 ]; then
  echo "invalid port: $PORT" >&2
  exit 2
fi
case "$WIDTH" in ''|*[!0-9]*) echo "invalid width: $WIDTH" >&2; exit 2 ;; esac
case "$HEIGHT" in ''|*[!0-9]*) echo "invalid height: $HEIGHT" >&2; exit 2 ;; esac

if [ "$BINARY" != "/usr/bin/zync" ]; then
  install -m 0755 "$BINARY" /usr/bin/zync
fi

if ! getent passwd zync-prelogin >/dev/null 2>&1; then
  useradd --system --no-create-home --home-dir / --shell /usr/sbin/nologin zync-prelogin
fi

install -d -m 0755 /etc/zync /etc/zync/prelogin
install -m 0644 "$CERT" /etc/zync/prelogin/cert.pem
install -o "$GDM_USER" -m 0600 "$KEY" /etc/zync/prelogin/key.pem

if [ -n "$TARGET_USER" ] && id -u "$TARGET_USER" >/dev/null 2>&1; then
  TARGET_HOME=$(getent passwd "$TARGET_USER" | cut -d: -f6)
  TARGET_GROUP=$(id -gn "$TARGET_USER")
  if [ ! -f "$TARGET_HOME/.config/zync/zync.pem" ] || [ ! -f "$TARGET_HOME/.config/zync/zync-key.pem" ]; then
    install -d -o "$TARGET_USER" -g "$TARGET_GROUP" -m 0700 "$TARGET_HOME/.config/zync"
    install -o "$TARGET_USER" -g "$TARGET_GROUP" -m 0644 "$CERT" "$TARGET_HOME/.config/zync/zync.pem"
    install -o "$TARGET_USER" -g "$TARGET_GROUP" -m 0600 "$KEY" "$TARGET_HOME/.config/zync/zync-key.pem"
  fi
fi

TMP_CRED=$(mktemp)
chmod 0600 "$TMP_CRED"
printf '%s' "$PASSWORD" | /usr/bin/zync credential-hash > "$TMP_CRED"
unset PASSWORD
if [ ! -s "$TMP_CRED" ]; then
  rm -f "$TMP_CRED"
  echo "could not hash pre-login passkey" >&2
  exit 1
fi
install -o root -g "$GDM_USER" -m 0640 "$TMP_CRED" /etc/zync/prelogin/credential
rm -f "$TMP_CRED"

cat > /etc/zync/prelogin.conf <<EOF
# Zync pre-login configuration. Keep this file readable by the greeter and
# user sessions, but keep the credential and TLS private key restricted.
listen=$LISTEN
port=$PORT
cert=/etc/zync/prelogin/cert.pem
key=/etc/zync/prelogin/key.pem
credential=/etc/zync/prelogin/credential
width=$WIDTH
height=$HEIGHT
EOF
chmod 0644 /etc/zync/prelogin.conf

install -D -m 0755 "$TEMPLATE_DIR/zync-prelogin-greeter" /usr/libexec/zync-prelogin-greeter
install -D -m 0755 "$TEMPLATE_DIR/zync-prelogin-user" /usr/libexec/zync-prelogin-user
install -D -m 0755 "$TEMPLATE_DIR/zync-prelogin-trigger" /usr/libexec/zync-prelogin-trigger
install -D -m 0755 "$TEMPLATE_DIR/zync-service-check" /usr/libexec/zync-service-check
install -D -m 0644 "$TEMPLATE_DIR/zync-prelogin.service" /etc/systemd/system/zync-prelogin.service
install -D -m 0644 "$TEMPLATE_DIR/org.zync.Prelogin.desktop" \
  /usr/share/gdm/greeter/autostart/org.zync.Prelogin.desktop
install -D -m 0644 "$TEMPLATE_DIR/org.zync.PreloginUser.desktop" \
  /etc/xdg/autostart/org.zync.PreloginUser.desktop
install -D -m 0644 "$TEMPLATE_DIR/org.zync.prelogin.conf" \
  /etc/dbus-1/system.d/org.zync.prelogin.conf

systemctl daemon-reload
systemctl reload dbus.service >/dev/null 2>&1 || true
systemctl enable --now zync-prelogin.service

if grep -q '^AutomaticLoginEnable=True' /etc/gdm3/daemon.conf 2>/dev/null; then
  echo "note: GDM automatic login is enabled; the pre-login greeter is used after logout unless you disable it." >&2
fi
if [ "$LISTEN" = "0.0.0.0" ]; then
  echo "note: listening on all interfaces; restrict port $PORT to WireGuard/LAN with a firewall." >&2
fi

echo "Zync pre-login enabled."
echo "GDM user: $GDM_USER"
echo "Listen: $LISTEN:$PORT"
echo "Capture size: ${WIDTH}x${HEIGHT}"
echo "Site login: use the pre-login passkey you just set, not your Linux password."
echo "After GDM login, Zync asks for your Linux account password once more."
echo "Reconnect/restart the greeter by logging out or rebooting."
echo "Uninstall with: sudo $0 --uninstall"
