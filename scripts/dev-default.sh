#!/usr/bin/env bash
# Quick development run: build the default Debug binary and start Zync with its
# default settings (OpenH264 H.264, port 7731, HTTPS with the mkcert certificate).
# Extra arguments are passed through to zync.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

while [ "$#" -gt 0 ]; do
  case "$1" in
    -h|--help)
      cat <<'EOF'
Usage: scripts/dev-default.sh [zync arguments...]

Build zync with the default Debug configuration and run it immediately.
Pass `--debug` after the script name for zync's per-second diagnostics, or
use `--` before zync arguments that start with a dash.

Examples:
  scripts/dev-default.sh
  scripts/dev-default.sh --debug
  scripts/dev-default.sh --listen 127.0.0.1 --insecure-http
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
zig build
exec "$ROOT/zig-out/bin/zync" "$@"
