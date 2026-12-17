#!/bin/sh
# Install Zync from a GitHub Release .deb package for this machine's
# architecture (amd64 or arm64). Downloads the package and its .sha256 file,
# verifies the checksum, installs it with apt/dpkg, and reloads the user
# systemd service when available.
set -eu

REPO="${ZYNC_REPO:-im-ng/zync}"
VERSION="${ZYNC_VERSION:-}"
ARCH=""
DRY_RUN=0

usage() {
  cat <<'EOF'
Usage: install.sh [--version TAG] [--arch ARCH] [--dry-run]

Download and install a prebuilt Zync .deb from GitHub Releases.

Options:
  --version TAG  Release tag (default: latest), for example v0.1.0.
  --arch ARCH    Debian architecture: amd64 or arm64 (default: uname -m).
  --dry-run      Print the download URL and package path without installing.
  -h, --help     Show this help.

Environment:
  ZYNC_REPO      GitHub repository (default im-ng/zync).
  ZYNC_VERSION   Release tag override.
EOF
}

die() {
  echo "install: $*" >&2
  exit 1
}

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "required command not found: $1"
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --version)
      [ "$#" -ge 2 ] || die "--version needs a tag"
      VERSION="$2"
      shift 2
      ;;
    --arch)
      [ "$#" -ge 2 ] || die "--arch needs amd64 or arm64"
      ARCH="$2"
      shift 2
      ;;
    --dry-run|-n)
      DRY_RUN=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "unknown option: $1 (try --help)"
      ;;
  esac
done

case "$(uname -s)" in
  Linux) ;;
  *) die "prebuilt Zync packages are for Linux only" ;;
esac

if [ -z "$ARCH" ]; then
  case "$(uname -m)" in
    x86_64|amd64) ARCH="amd64" ;;
    aarch64|arm64) ARCH="arm64" ;;
    *) die "unsupported architecture $(uname -m); release packages exist for amd64 and arm64" ;;
  esac
fi
case "$ARCH" in
  amd64|arm64) ;;
  *) die "unsupported Debian architecture: $ARCH (expected amd64 or arm64)" ;;
esac

need_cmd curl
need_cmd sha256sum

if [ -z "$VERSION" ]; then
  effective="$(curl -fsSLI -o /dev/null -w '%{url_effective}' "https://github.com/$REPO/releases/latest")" ||
    die "could not determine the latest release for $REPO"
  VERSION="${effective##*/}"
  [ -n "$VERSION" ] && [ "$VERSION" != "latest" ] ||
    die "could not determine the latest release tag for $REPO"
fi

case "$VERSION" in
  v*) TAG="$VERSION" ;;
  *) TAG="v$VERSION" ;;
esac
PKG_VERSION="${TAG#v}"
DEB_NAME="zync_${PKG_VERSION}-1_${ARCH}.deb"
BASE_URL="https://github.com/$REPO/releases/download/$TAG"
DEB_URL="$BASE_URL/$DEB_NAME"
SHA_URL="$DEB_URL.sha256"

if [ "$DRY_RUN" -eq 1 ]; then
  echo "install: release $TAG ($ARCH)"
  echo "install: would download $DEB_URL"
  echo "install: would verify $SHA_URL"
  echo "install: would install $DEB_NAME with apt-get/dpkg"
  exit 0
fi

if [ "$(id -u)" -eq 0 ]; then
  SUDO=""
elif command -v sudo >/dev/null 2>&1; then
  SUDO="sudo"
else
  die "need root or sudo to install the .deb"
fi

TMPDIR_RELEASE="$(mktemp -d)"
trap 'rm -rf "$TMPDIR_RELEASE"' EXIT HUP INT TERM
cd "$TMPDIR_RELEASE"

echo "install: downloading $DEB_URL"
curl -fL --retry 3 -o "$DEB_NAME" "$DEB_URL"
curl -fL --retry 3 -o "$DEB_NAME.sha256" "$SHA_URL"

echo "install: verifying checksum"
sha256sum -c "$DEB_NAME.sha256"

echo "install: installing $DEB_NAME"
if command -v apt-get >/dev/null 2>&1; then
  $SUDO env DEBIAN_FRONTEND=noninteractive apt-get install -y "$TMPDIR_RELEASE/$DEB_NAME"
elif command -v dpkg >/dev/null 2>&1; then
  $SUDO dpkg -i "$TMPDIR_RELEASE/$DEB_NAME"
else
  die "need apt-get or dpkg to install the .deb"
fi

if [ -n "${SUDO_USER:-}" ] || [ "$(id -u)" -ne 0 ]; then
  # Refresh the invoking user's systemd manager so the unit appears without
  # requiring a logout.
  if command -v systemctl >/dev/null 2>&1; then
    systemctl --user daemon-reload >/dev/null 2>&1 || true
    systemctl --user restart zync.service >/dev/null 2>&1 || true
  fi
fi

cat <<EOF
install: installed Zync $TAG

Next steps:
  1. Create the HTTPS certificate in ~/.config/zync if you have not already:
       mkdir -p ~/.config/zync
       mkcert -install
       mkcert -cert-file ~/.config/zync/zync.pem -key-file ~/.config/zync/zync-key.pem \\
         <LAN-IP> localhost 127.0.0.1
  2. Log out and back in, or start the user service:
       systemctl --user daemon-reload
       systemctl --user start zync.service
  3. Open https://<LAN-IP>:7731 in a browser.
EOF
