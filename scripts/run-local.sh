#!/usr/bin/env bash
# Build Zync from this checkout and run it. Extra arguments go to zync.
# Use ZYNC_OPTIMIZE=Debug for a debug build; ReleaseFast is the default.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OPTIMIZE="${ZYNC_OPTIMIZE:-ReleaseFast}"

while [ "$#" -gt 0 ]; do
  case "$1" in
    --debug)
      OPTIMIZE="Debug"
      shift
      ;;
    -h|--help)
      cat <<'EOF'
Usage: scripts/run-local.sh [--debug] [--] [zync arguments...]

Build zync from this checkout, then start it. Build flags:
  --debug   Build with -Doptimize=Debug instead of ReleaseFast.

Examples:
  scripts/run-local.sh
  scripts/run-local.sh --listen 127.0.0.1 --insecure-http
EOF
      exit 0
      ;;
    --)
      shift
      break
      ;;
    *)
      break
      ;;
  esac
done

cd "$ROOT"
zig build "-Doptimize=${OPTIMIZE}"
exec "$ROOT/zig-out/bin/zync" "$@"
