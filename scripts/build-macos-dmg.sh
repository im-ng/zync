#!/usr/bin/env bash
# Build an unsigned/ad-hoc or Developer ID signed Zync.app and a distributable
# DMG. This gets the macOS backend into a bundle for local testing; notarized
# distribution and LaunchAgent/tray onboarding come later.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="$(sed -n 's/^[[:space:]]*\.version = "\([^"]*\)".*/\1/p' "$ROOT/build.zig.zon" | head -1)"
VERSION="${VERSION:-0.2.0}"
OUT_DIR="${ZYNC_DMG_DIR:-$ROOT/dist}"
APP_ID="${ZYNC_APP_ID:-io.github.im-ng.zync}"
IDENTITY="${CODESIGN_IDENTITY:--}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"
SKIP_BUILD=0

usage() {
  cat <<'EOF'
Usage: scripts/build-macos-dmg.sh [--no-build] [--output DIR] [--identity NAME]
                                 [--notary-profile NAME]

Build dist/Zync-<version>.dmg containing Zync.app.

Options:
  --no-build            Use the existing zig-out/bin/zync instead of rebuilding.
  --output DIR          Write the .dmg to DIR (default dist/).
  --identity NAME       codesign identity (default "-": ad-hoc; set CODESIGN_IDENTITY
                        or pass a Developer ID Application identity for signing).
  --notary-profile NAME Submit the signed DMG to Apple notarization with this
                        notarytool keychain profile, then staple it. Requires a
                        non-ad-hoc identity.
  -h, --help            Show this help.

Environment:
  ZYNC_APP_ID      CFBundleIdentifier (default io.github.im-ng.zync).
  ZYNC_DMG_DIR     Output directory (default dist/).
  CODESIGN_IDENTITY  Signing identity; "-" means ad-hoc.
  NOTARY_PROFILE   notarytool keychain profile; empty skips notarization.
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
        echo "build-macos-dmg: --output needs a directory" >&2
        exit 1
      fi
      OUT_DIR="$2"
      shift 2
      ;;
    --identity)
      if [ "$#" -lt 2 ]; then
        echo "build-macos-dmg: --identity needs a name" >&2
        exit 1
      fi
      IDENTITY="$2"
      shift 2
      ;;
    --notary-profile)
      if [ "$#" -lt 2 ]; then
        echo "build-macos-dmg: --notary-profile needs a name" >&2
        exit 1
      fi
      NOTARY_PROFILE="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "build-macos-dmg: unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

for tool in codesign hdiutil install_name_tool otool plutil; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "build-macos-dmg: missing macOS tool: $tool" >&2
    exit 1
  fi
done

if [ "$(uname -s)" != "Darwin" ]; then
  echo "build-macos-dmg: only runs on macOS" >&2
  exit 1
fi

if [ -n "$NOTARY_PROFILE" ] && [ "$IDENTITY" = "-" ]; then
  echo "build-macos-dmg: notarization requires a non-ad-hoc signing identity" >&2
  exit 1
fi

if [ "$SKIP_BUILD" -eq 0 ]; then
  echo "build-macos-dmg: building zync (ReleaseFast, baseline CPU)"
  (cd "$ROOT" && zig build -Doptimize=ReleaseFast -Dcpu=baseline)
fi

BIN="$ROOT/zig-out/bin/zync"
if [ ! -x "$BIN" ]; then
  echo "build-macos-dmg: missing $BIN" >&2
  exit 1
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/zync-dmg.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
STAGE="$WORK/dmg"
APP="$STAGE/Zync.app"
CONTENTS="$APP/Contents"
FRAMEWORKS="$CONTENTS/Frameworks"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources" "$FRAMEWORKS"

install -m 0755 "$BIN" "$CONTENTS/MacOS/zync"
sed -e "s/@VERSION@/$VERSION/g" -e "s/@APP_ID@/$APP_ID/g" \
  "$ROOT/packaging/macos/Info.plist" > "$CONTENTS/Info.plist"
plutil -lint "$CONTENTS/Info.plist" >/dev/null
install -m 0644 "$ROOT/src/web/zync.png" "$CONTENTS/Resources/zync.png"
install -m 0644 "$ROOT/packaging/macos/Zync.icns" "$CONTENTS/Resources/Zync.icns"
install -m 0644 "$ROOT/packaging/macos/README.txt" "$STAGE/README.txt"

# Bundle the OpenSSL dylibs that zync links against and rewrite everything to
# use the bundle's Frameworks directory. System frameworks stay untouched.
# Dependencies are followed recursively because libssl may reference a
# Cellar-qualified libcrypto path even when the binary references the opt path.
DEPS="$WORK/openssl-deps.txt"
: > "$DEPS"

collect_deps() {
  local file="$1"
  local line dep base
  while IFS= read -r line; do
    dep="${line%% (*}"
    dep="${dep#"${dep%%[![:space:]]*}"}"
    case "$dep" in
      */libssl*.dylib|*/libcrypto*.dylib)
        base="$(basename "$dep")"
        if ! grep -Fq "$dep|$base" "$DEPS"; then
          printf '%s|%s\n' "$dep" "$base" >> "$DEPS"
          if [ ! -f "$FRAMEWORKS/$base" ]; then
            if [ ! -f "$dep" ]; then
              echo "build-macos-dmg: missing OpenSSL library: $dep" >&2
              exit 1
            fi
            install -m 0755 "$dep" "$FRAMEWORKS/$base"
            chmod u+w "$FRAMEWORKS/$base"
            collect_deps "$FRAMEWORKS/$base"
          fi
        fi
        ;;
    esac
  done < <(otool -L "$file" | tail -n +2)
}

collect_deps "$BIN"

if [ ! -s "$DEPS" ]; then
  echo "build-macos-dmg: zync has no OpenSSL dylib dependencies; expected libssl/libcrypto" >&2
  exit 1
fi

while IFS='|' read -r dep base; do
  install_name_tool -id "@rpath/$base" "$FRAMEWORKS/$base"
done < "$DEPS"

while IFS='|' read -r dep base; do
  install_name_tool -change "$dep" "@rpath/$base" "$CONTENTS/MacOS/zync"
  for lib in "$FRAMEWORKS"/*.dylib; do
    if otool -L "$lib" 2>/dev/null | grep -Fq "$dep"; then
      install_name_tool -change "$dep" "@rpath/$base" "$lib"
    fi
  done
done < "$DEPS"

if ! otool -L "$CONTENTS/MacOS/zync" | grep -Fq "@executable_path/../Frameworks"; then
  install_name_tool -add_rpath "@executable_path/../Frameworks" "$CONTENTS/MacOS/zync" 2>/dev/null || true
fi

for binary in "$CONTENTS/MacOS/zync" "$FRAMEWORKS"/*.dylib; do
  if otool -L "$binary" | grep -Eq '(/opt/homebrew/|/usr/local/)'; then
    echo "build-macos-dmg: external library path remains in $binary" >&2
    otool -L "$binary" >&2
    exit 1
  fi
done

if [ "$IDENTITY" = "-" ]; then
  echo "build-macos-dmg: ad-hoc signing Zync.app (re-grant TCC permissions after rebuilds)"
  for lib in "$FRAMEWORKS"/*.dylib; do
    codesign --force --sign - "$lib" >/dev/null
  done
  codesign --force --sign - "$APP" >/dev/null
else
  echo "build-macos-dmg: signing Zync.app with $IDENTITY"
  for lib in "$FRAMEWORKS"/*.dylib; do
    codesign --force --options runtime --timestamp --sign "$IDENTITY" "$lib" >/dev/null
  done
  codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP" >/dev/null
fi
codesign --verify --deep --strict --verbose=1 "$APP"

ln -s /Applications "$STAGE/Applications"

mkdir -p "$OUT_DIR"
DMG="$OUT_DIR/Zync-$VERSION.dmg"
rm -f "$DMG"
hdiutil create \
  -volname "Zync $VERSION" \
  -srcfolder "$STAGE" \
  -ov -format UDZO \
  "$DMG" >/dev/null

if [ "$IDENTITY" != "-" ]; then
  codesign --force --sign "$IDENTITY" "$DMG" >/dev/null
fi

if [ -n "$NOTARY_PROFILE" ]; then
  echo "build-macos-dmg: submitting $DMG to Apple notarization (profile: $NOTARY_PROFILE)"
  xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
  xcrun stapler validate "$DMG"
  if [ -d "$APP" ]; then
    xcrun stapler staple "$APP" 2>/dev/null || true
  fi
fi

DMG_BASE="$(basename "$DMG")"
(
  cd "$OUT_DIR"
  shasum -a 256 "$DMG_BASE" > "$DMG_BASE.sha256"
)

echo "build-macos-dmg: wrote $DMG"
echo "build-macos-dmg: wrote $DMG.sha256"
echo "build-macos-dmg: verify with: hdiutil attach '$DMG' && /Volumes/Zync\\ $VERSION/Zync.app/Contents/MacOS/zync --version"
if [ "$IDENTITY" = "-" ]; then
  echo "build-macos-dmg: ad-hoc signed; Gatekeeper will warn when downloaded from the internet" >&2
fi
