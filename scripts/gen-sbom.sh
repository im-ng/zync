#!/usr/bin/env bash
# Generate a CycloneDX SBOM for Zync from build.zig.zon and, when a built binary
# is available, the Debian runtime packages it links.
set -euo pipefail

manifest="${ZYNC_MANIFEST:-build.zig.zon}"
output="${ZYNC_SBOM:-final-sbom.json}"
binary="${ZYNC_BINARY:-}"

for tool in awk jq; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "error: required tool '$tool' not found on PATH" >&2
        exit 1
    fi
done

if [ ! -f "$manifest" ]; then
    echo "error: manifest '$manifest' not found" >&2
    exit 1
fi

project_name=$(sed -n 's/^[[:space:]]*\.name[[:space:]]*=[[:space:]]*\.\([A-Za-z0-9_]*\).*/\1/p' "$manifest" | head -1)
project_version=$(sed -n 's/^[[:space:]]*\.version[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$manifest" | head -1)

if [ -z "$project_name" ] || [ -z "$project_version" ]; then
    echo "error: could not read .name / .version from '$manifest'" >&2
    exit 1
fi

# Collect Zig package dependencies when the manifest has any.
deps=$(
    awk '
        /^[[:space:]]*\.[A-Za-z_][A-Za-z0-9_]*[[:space:]]*=[[:space:]]*\.[{][[:space:]]*$/ {
            dep = $0
            sub(/^[[:space:]]*\./, "", dep)
            sub(/[[:space:]]*=.*/, "", dep)
            url = ""
            next
        }
        /^[[:space:]]*\.url[[:space:]]*=/ && dep != "" {
            line = $0
            sub(/^[^"]*"/, "", line)
            sub(/".*$/, "", line)
            url = line
            next
        }
        /^[[:space:]]*\.hash[[:space:]]*=/ && dep != "" {
            line = $0
            sub(/^[^"]*"/, "", line)
            sub(/".*$/, "", line)
            if (url != "") {
                print dep "\t" url "\t" line
            }
            dep = ""
            url = ""
        }
    ' "$manifest"
)

zig_components='[]'
if [ -n "$deps" ]; then
    bad=$(printf '%s\n' "$deps" | awk -F '\t' '$3 !~ /^[^-]+-[0-9]/ { print }')
    if [ -n "$bad" ]; then
        echo "error: could not parse version from dependency hash:" >&2
        printf '%s\n' "$bad" >&2
        exit 1
    fi
    zig_components=$(
        printf '%s\n' "$deps" | jq -R -s '
            split("\n")
            | map(select(length > 0))
            | map(
                split("\t") as $d
                | ($d[2] | split("-")[1]) as $version
                | {
                    type: "library",
                    name: $d[0],
                    version: $version,
                    "bom-ref": ("pkg:generic/" + $d[0] + "@" + $version),
                    purl: ("pkg:generic/" + $d[0] + "@" + $version),
                    properties: [
                        { name: "zig:url", value: $d[1] },
                        { name: "zig:package-hash", value: $d[2] }
                    ],
                    externalReferences: [
                        {
                            type: "vcs",
                            url: ($d[1] | sub("^git\\+"; "") | sub("#.*$"; ""))
                        }
                    ]
                }
            )
        '
    )
fi

# Map the shared libraries of a built binary back to their Debian/Ubuntu
# packages so the SBOM describes the actual dynamic runtime dependencies.
system_components='[]'
if [ -n "$binary" ] && [ -x "$binary" ] && command -v ldd >/dev/null 2>&1 && command -v dpkg-query >/dev/null 2>&1; then
    packages=$(
        ldd "$binary" 2>/dev/null | awk '
            /=> \// { print $3 }
            /^\// { print $1 }
        ' | while IFS= read -r lib; do
            [ -e "$lib" ] || continue
            real=$(readlink -f "$lib" 2>/dev/null || printf '%s' "$lib")
            pkg=$(dpkg -S "$real" 2>/dev/null | head -1 | cut -d: -f1 | cut -d, -f1 || true)
            [ -n "$pkg" ] && printf '%s\n' "$pkg"
        done | sort -u
    )
    if [ -n "$packages" ]; then
        rows=""
        while IFS= read -r pkg; do
            [ -n "$pkg" ] || continue
            version=$(dpkg-query -W -f='${Version}' "$pkg" 2>/dev/null || true)
            arch=$(dpkg-query -W -f='${Architecture}' "$pkg" 2>/dev/null || true)
            [ -n "$version" ] || continue
            rows="${rows}${pkg}\t${version}\t${arch}\n"
        done <<EOF
$packages
EOF
        system_components=$(
            printf '%b' "$rows" | jq -R -s '
                split("\n")
                | map(select(length > 0))
                | map(
                    split("\t") as $d
                    | {
                        type: "library",
                        name: $d[0],
                        version: $d[1],
                        "bom-ref": ("pkg:deb/debian/" + $d[0] + "@" + $d[1] + "?arch=" + ($d[2] // "")),
                        purl: ("pkg:deb/debian/" + $d[0] + "@" + $d[1] + "?arch=" + ($d[2] // ""))
                    }
                )
            '
        )
    fi
fi

components=$(jq -n --argjson zig "$zig_components" --argjson sys "$system_components" '$zig + $sys')
serial=$(cat /proc/sys/kernel/random/uuid 2>/dev/null || uuidgen 2>/dev/null || true)

jq -n \
    --arg name "$project_name" \
    --arg version "$project_version" \
    --arg serial "$serial" \
    --argjson components "$components" \
    '{
        bomFormat: "CycloneDX",
        specVersion: "1.6",
        version: 1,
        metadata: {
            timestamp: (now | strftime("%Y-%m-%dT%H:%M:%SZ")),
            tools: [ { vendor: "zync", name: "scripts/gen-sbom.sh", version: "1.0.0" } ],
            lifecycles: [ { phase: "build" } ],
            component: {
                type: "application",
                name: $name,
                version: $version,
                "bom-ref": ("pkg:generic/" + $name + "@" + $version),
                purl: ("pkg:generic/" + $name + "@" + $version)
            }
        },
        components: $components,
        dependencies: [
            {
                ref: ("pkg:generic/" + $name + "@" + $version),
                dependsOn: [ $components[]."bom-ref" ]
            }
        ]
    }
    | if $serial == "" then . else . + { serialNumber: ("urn:uuid:" + $serial) } end' > "$output"

count=$(jq '.components | length' "$output")
echo "==> wrote $output with $count components"
