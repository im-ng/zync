#!/usr/bin/env bash
# Keep the repository's timeline docs and the VitePress site showing the same
# history. The root files are what the repository shows; docs/ is the canonical
# published site, so each copy is rewritten for its destination before build.
set -eu

# Resolve from the script location so this works no matter where it is called.
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

# Fail before copying anything if the site tree or a source file is missing.
for f in docs/README.md THIRD_PARTY_NOTICES.md; do
	if [ ! -f "$ROOT/$f" ]; then
		echo "sync-docs: missing $ROOT/$f" >&2
		exit 1
	fi
done

# cp "$ROOT/roadmap.md" "$ROOT/docs/roadmap.md"
# cp "$ROOT/changelog.md" "$ROOT/docs/changelog.md"

# docs/README.md is excluded from the VitePress build; start.md is its
# published copy, so links to the hub in the timelines must point there.
# Add the page frontmatter here so docs/README.md stays clean on GitHub.
cat >"$ROOT/docs/start.md" <<'EOF'
---
title: Zync
description: "Zync: mental model, setup guide, CLI and API reference, architecture, design decisions, limitations, operations, and roadmap."
---

EOF
cat "$ROOT/docs/README.md" >>"$ROOT/docs/start.md"

# Generate the published third-party license page from the root notice file.
cat >"$ROOT/docs/licenses.md" <<'EOF'
---
title: Third-Party Licenses
description: "Third-party components, licenses, and distribution notices for Zync source and compiled Debian packages."
---

EOF
cat "$ROOT/THIRD_PARTY_NOTICES.md" >>"$ROOT/docs/licenses.md"
# The generated site does not serve the repository root LICENSE as a page.
# Rewrite through a temp file so the script works with both BSD and GNU sed.
sed \
	's|](LICENSE)|](https://github.com/im-ng/zync/blob/HEAD/LICENSE)|g' \
	"$ROOT/docs/licenses.md" > "$ROOT/docs/licenses.md.tmp"
mv "$ROOT/docs/licenses.md.tmp" "$ROOT/docs/licenses.md"

# for f in roadmap.md changelog.md; do
#   # Rewrite in a temp file, then move: a failed sed leaves the copy intact
#   # instead of truncating it.
#   sed -e 's|(docs/README\.md)|(./start.md)|g' "$ROOT/docs/$f" > "$ROOT/docs/$f.tmp"
#   mv "$ROOT/docs/$f.tmp" "$ROOT/docs/$f"
# done
