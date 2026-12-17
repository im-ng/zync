# Zync Release Checklist

The `Release` workflow (`.github/workflows/release.yml`) builds the amd64 and
arm64 Debian packages, the installer, checksums, and the SBOM, then publishes
them to the GitHub Release for a `vX.Y.Z` tag. This checklist covers the
human-verified parts.

## Pre-release

- [ ] `zig fmt --check build.zig build.zig.zon src` is clean.
- [ ] `zig build test` and `zig build test -Doptimize=ReleaseSafe` are green on the commit to be tagged.
- [ ] `bun install --frozen-lockfile` and `bun run docs:build` are green.
- [ ] `build.zig.zon` `version` field matches the release tag (tags are `vX.Y.Z`).
- [ ] `changelog.md` has an entry for the new version with date and notable changes.
- [ ] `zig build -Doptimize=ReleaseFast -Dcpu=baseline` and `scripts/build-deb.sh --no-build --output dist` succeed locally.
- [ ] SBOM job in `.github/workflows/release.yml` produced `final-sbom.json` and it is attached to the release (see `SECURITY.md`).

## Tagging and building

- [ ] Tag the commit: `git tag vX.Y.Z && git push origin vX.Y.Z`.
- [ ] Wait for the `Release` workflow to finish on both Linux targets
      (amd64 on `ubuntu-latest`, arm64 on `ubuntu-24.04-arm`).
- [ ] Verify each asset sha256 matches the `*.sha256` files in the release:
      `zync_<version>-1_amd64.deb`, `zync_<version>-1_arm64.deb`, and `install.sh`.
- [ ] Confirm `final-sbom.json` is attached.
- [ ] Verify attestations apply to the packages and SBOM:
      `gh attestation verify zync_<version>-1_amd64.deb -R im-ng/zync`.

## Smoke test the release assets

- [ ] Dry-run the installer:
      `docs/public/install.sh --version vX.Y.Z --arch amd64 --dry-run`
- [ ] On a test VM, install the `.deb` from the release and verify the user
      service starts at graphical login with the default OpenH264 H.264 encoder.
- [ ] Verify `https://im-ng.github.io/zync/install.sh` is published by the
      Pages deploy on `main` and matches `docs/public/install.sh`.
- [ ] Verify `sudo apt remove zync` and `sudo zync-remove` clean up as
      documented in `docs/operations.md`.

## Post-release

- [ ] Announce in the project's release channel.
- [ ] Close the milestone / tracking issue for the version.
- [ ] If this is a security release, follow the disclosure plan in `SECURITY.md`.
