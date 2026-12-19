#!/usr/bin/env bash
# Experimental: allow one user to start and stop one preconfigured wg-quick
# interface from Zync Hub through polkit without prompting for a password.
set -euo pipefail

INTERFACE="wg0"
TARGET_USER="${SUDO_USER:-${USER:-}}"

usage() {
  cat <<'USAGE'
Usage: sudo scripts/setup-wireguard-polkit.sh [--interface NAME] [--user NAME]

Install a narrow polkit rule allowing one user to start/stop
wg-quick@<interface>.service with systemctl.

Options:
  --interface NAME  WireGuard interface (default: wg0)
  --user NAME       Desktop user (default: SUDO_USER or USER)
  -h, --help        Show this help
USAGE
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --interface)
      [ "$#" -ge 2 ] || { echo "setup-wireguard-polkit: --interface needs a name" >&2; exit 1; }
      INTERFACE="$2"
      shift 2
      ;;
    --user)
      [ "$#" -ge 2 ] || { echo "setup-wireguard-polkit: --user needs a name" >&2; exit 1; }
      TARGET_USER="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "setup-wireguard-polkit: unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if [ "$(id -u)" -ne 0 ]; then
  echo "setup-wireguard-polkit: run as root (for example: sudo $0 --interface $INTERFACE --user $TARGET_USER)" >&2
  exit 1
fi
if ! getent passwd "$TARGET_USER" >/dev/null 2>&1; then
  echo "setup-wireguard-polkit: unknown user: $TARGET_USER" >&2
  exit 1
fi
if ! [[ "$INTERFACE" =~ ^[A-Za-z0-9_=+.-]{1,15}$ ]]; then
  echo "setup-wireguard-polkit: invalid interface name: $INTERFACE" >&2
  exit 1
fi
if ! [[ "$TARGET_USER" =~ ^[A-Za-z_][A-Za-z0-9_.-]*$ ]]; then
  echo "setup-wireguard-polkit: invalid user name: $TARGET_USER" >&2
  exit 1
fi

RULES_DIR="/etc/polkit-1/rules.d"
RULE_FILE="$RULES_DIR/50-zync-hub-wireguard-${INTERFACE}.rules"
mkdir -p "$RULES_DIR"
cat >"$RULE_FILE" <<RULES
polkit.addRule(function(action, subject) {
    if (action.id == "org.freedesktop.systemd1.manage-units" &&
        subject.user == "${TARGET_USER}" &&
        action.lookup("unit") == "wg-quick@${INTERFACE}.service" &&
        (action.lookup("verb") == "start" || action.lookup("verb") == "stop")) {
        return polkit.Result.YES;
    }
});
RULES
chmod 0644 "$RULE_FILE"
echo "setup-wireguard-polkit: wrote $RULE_FILE for user $TARGET_USER and wg-quick@${INTERFACE}.service"
