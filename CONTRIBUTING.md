# Contributing to Zync

Zync welcomes issues, documentation fixes, and focused pull requests.

## For humans

- Read the [documentation](docs/README.md) first; `docs/guide.md` covers the
  setup path and `docs/operations.md` covers verification and troubleshooting.
- Keep changes consistent with the existing Zig style and comments. Code lives
  under `src/`; the remaining low-level C/C++ bridges (PipeWire, the OpenH264
  C++ shim, and direct VA-API/NVENC shims) live in `src/c/`.
- Verify before opening a PR:

  ```bash
  zig fmt --check build.zig build.zig.zon src
  zig build test
  zig build test -Doptimize=ReleaseSafe
  bun install --frozen-lockfile
  bun run docs:build
  ```

- For release-package changes, also build a `.deb`:

  ```bash
  zig build -Doptimize=ReleaseFast -Dcpu=baseline
  scripts/build-deb.sh --no-build --output dist
  ```

- Update `docs/` whenever behavior, defaults, or flags change. The VitePress
  site is built from `docs/`; `docs/start.md` is generated from `docs/README.md`
  by `scripts/sync-docs.sh`.

## For AI agents

- Treat `docs/limitations.md`, `docs/decisions.md`, and `docs/api.md` as the
  source of truth for user-visible behavior and defaults.
- Keep changes small and scoped. Do not add fallback behavior that changes the
  documented defaults without updating the documentation.
- Never silently fall back between encoders: H.264 via OpenH264 (`--gpu cpu`)
  is the default, hardware VA-API/NVENC requires `--gpu auto`/`vaapi`/`nvenc`,
  and VP9/VP8 require `--video vp9`/`vp8`. The dormant x264 wrapper is never
  called, no x264 stub is compiled, and FFmpeg must not be linked.

## Testing on VMs

Cross-distro behavior is documented in [Testing on VMs](docs/testing-vms.md).
Use QEMU VMs for installation, portal, and protocol checks; use bare metal or
GPU passthrough for VA-API/NVENC checks and performance measurements.

## Reporting Security Issues

Do not open public issues for security problems. Follow [SECURITY.md](SECURITY.md).
