.PHONY: clean build test fmt docs

# Build the library with the default (Debug) optimize mode.
build:
	zig build

# Tests run in both modes because ReleaseSafe catches different failures.
test:
	zig build test
	zig build test -Doptimize=ReleaseSafe

# Check the same paths CI checks.
fmt:
	zig fmt --check build.zig build-common.zig build-linux.zig build-macos.zig build.zig.zon src examples

# The docs site is built by VitePress through Bun.
docs:
	bun run docs:build

clean:
	rm -rf node_modules/
	rm -rf .zig-cache zig-out zig-pkg dist
	rm -rf docs/.vitepress/cache docs/.vitepress/dist
