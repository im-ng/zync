#!/usr/bin/env bash
# Remove Zync installed from the .deb package (or scripts/install.sh), including
# package files, systemd units, icons, certificates, and portal restore tokens.
set -euo pipefail

DRY_RUN=0
TARGET_USER=""

usage() {
  cat <<'EOF'
Usage: remove.sh [--dry-run] [--user NAME]

Remove Zync and all its references from the system and the target user's home.

Options:
  --dry-run     Print what would be removed without deleting anything.
  --user NAME   Clean this user's ~/.config/zync and user systemd units.
                Defaults to SUDO_USER, or all normal users when run as root.
  -h, --help    Show this help.
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --dry-run|-n)
      DRY_RUN=1
      shift
      ;;
    --user)
      if [ "$#" -lt 2 ]; then
        echo "remove: --user needs a username" >&2
        exit 1
      fi
      TARGET_USER="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "remove: unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if [ "$DRY_RUN" -eq 0 ] && [ "$(id -u)" -ne 0 ]; then
  echo "remove: run as root (for example: sudo $0)" >&2
  exit 1
fi

if [ -n "$TARGET_USER" ] && ! getent passwd "$TARGET_USER" >/dev/null 2>&1; then
  echo "remove: unknown user: $TARGET_USER" >&2
  exit 1
fi

remove_path() {
  local path="$1"
  if [ ! -e "$path" ] && [ ! -L "$path" ]; then
    return 0
  fi
  if [ "$DRY_RUN" -eq 1 ]; then
    printf 'remove: would remove %s\n' "$path"
  else
    rm -rf -- "$path"
    printf 'remove: removed %s\n' "$path"
  fi
}

run_systemctl_user() {
  local runtime="$1"
  local bus="$2"
  local user="$3"
  shift 3
  if ! command -v runuser >/dev/null 2>&1; then
    return 0
  fi
  if [ "$DRY_RUN" -eq 1 ]; then
    printf 'remove: would run user systemctl (%s) for %s\n' "$user" "$*"
    return 0
  fi
  runuser -u "$user" -- env \
    XDG_RUNTIME_DIR="$runtime" \
    DBUS_SESSION_BUS_ADDRESS="unix:path=$bus" \
    systemctl --user "$@" >/dev/null 2>&1 || true
}

all_users() {
  local name _ uid _ _ home _
  while IFS=: read -r name _ uid _ _ home _; do
    if [ "$uid" -ge 1000 ] || [ "$name" = root ]; then
      if [ -n "$home" ] && [ -d "$home" ]; then
        printf '%s\n' "$name"
      fi
    fi
  done < <(getent passwd)
}

echo "remove: stopping Zync and active user services"
for runtime in /run/user/[0-9]*; do
  [ -d "$runtime" ] || continue
  uid="${runtime##*/}"
  bus="$runtime/bus"
  [ -S "$bus" ] || continue
  user="$(getent passwd "$uid" 2>/dev/null | cut -d: -f1 || true)"
  [ -n "$user" ] || continue
  run_systemctl_user "$runtime" "$bus" "$user" stop zync.service
done
if command -v pkill >/dev/null 2>&1; then
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "remove: would stop remaining zync processes"
  else
    pkill -x zync >/dev/null 2>&1 || true
  fi
fi

if [ -n "$TARGET_USER" ]; then
  users=("$TARGET_USER")
elif [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != "root" ]; then
  users=("$SUDO_USER")
else
  mapfile -t users < <(all_users)
fi

for user in "${users[@]}"; do
  [ -n "$user" ] || continue
  home="$(getent passwd "$user" 2>/dev/null | cut -d: -f6 || true)"
  [ -n "$home" ] || continue
  [ -d "$home" ] || continue
  remove_path "$home/.config/zync"
  remove_path "$home/.local/bin/zync"
  remove_path "$home/.local/share/icons/hicolor/128x128/apps/zync.png"
  remove_path "$home/.config/systemd/user/zync.service"
  if [ -d "$home/.config/systemd/user" ]; then
    while IFS= read -r link; do
      [ -n "$link" ] || continue
      remove_path "$link"
    done < <(find "$home/.config/systemd/user" -maxdepth 3 -type l -name zync.service 2>/dev/null)
  fi
  runtime="/run/user/$(id -u "$user" 2>/dev/null || true)"
  if [ -d "$runtime" ] && [ -S "$runtime/bus" ]; then
    run_systemctl_user "$runtime" "$runtime/bus" "$user" daemon-reload
  fi
done

# Remove the package through apt/dpkg when it is still installed. This runs the
# package's prerm/postrm scripts and removes the package-owned system files.
if command -v dpkg-query >/dev/null 2>&1 &&
   dpkg-query -W -f='${Status}' zync 2>/dev/null | grep -q 'install ok installed'; then
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "remove: would purge package zync"
  elif command -v apt-get >/dev/null 2>&1; then
    DEBIAN_FRONTEND=noninteractive apt-get purge -y zync || {
      echo "remove: apt-get purge failed; continuing with leftover cleanup" >&2
    }
  else
    dpkg --purge zync || {
      echo "remove: dpkg purge failed; continuing with leftover cleanup" >&2
    }
  fi
fi

for path in \
  /usr/bin/zync \
  /usr/bin/zync-remove \
  /usr/sbin/zync-prelogin-setup \
  /usr/libexec/zync-prelogin-greeter \
  /usr/libexec/zync-prelogin-user \
  /usr/libexec/zync-prelogin-trigger \
  /usr/libexec/zync-service-check \
  /usr/share/zync/prelogin \
  /usr/share/gdm/greeter/autostart/org.zync.Prelogin.desktop \
  /etc/xdg/autostart/org.zync.PreloginUser.desktop \
  /etc/systemd/system/zync-prelogin.service \
  /etc/dbus-1/system.d/org.zync.prelogin.conf \
  /etc/zync/prelogin.conf \
  /etc/zync/prelogin \
  /usr/lib/systemd/user/zync.service \
  /usr/lib/systemd/user/graphical-session.target.wants/zync.service \
  /etc/systemd/user/zync.service \
  /etc/systemd/user/graphical-session.target.wants/zync.service \
  /usr/share/icons/hicolor/128x128/apps/zync.png \
  /usr/share/doc/zync \
  /etc/pam.d/zync
do
  remove_path "$path"
done
if [ "$DRY_RUN" -eq 0 ]; then
  systemctl disable --now zync-prelogin.service >/dev/null 2>&1 || true
  if getent passwd zync-prelogin >/dev/null 2>&1; then
    userdel zync-prelogin >/dev/null 2>&1 || true
  fi
  if command -v gtk-update-icon-cache >/dev/null 2>&1; then
    gtk-update-icon-cache -q -t /usr/share/icons/hicolor >/dev/null 2>&1 || true
  fi
  for runtime in /run/user/[0-9]*; do
    [ -d "$runtime" ] || continue
    uid="${runtime##*/}"
    bus="$runtime/bus"
    [ -S "$bus" ] || continue
    user="$(getent passwd "$uid" 2>/dev/null | cut -d: -f1 || true)"
    [ -n "$user" ] || continue
    run_systemctl_user "$runtime" "$bus" "$user" daemon-reload
  done
fi

echo "remove: Zync removed"
