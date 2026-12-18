#!/usr/bin/env bash
# Experimental: build and run the DVUI Zync Hub control panel.
# The first build fetches DVUI and its wio backend with Zig's package manager.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

zig build -Dhub=true -Doptimize=ReleaseFast
exec "$ROOT/zig-out/bin/zync-hub" "$@"
