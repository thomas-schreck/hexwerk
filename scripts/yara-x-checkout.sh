#!/bin/sh
# Checks out YARA-X at the version THIRD_PARTY_NOTICES.md was generated for
# and applies security/crate-overrides.txt to its Cargo.lock. The build, the
# audit, the SBOM and the notices all start from this, so they describe the
# same crates.
#   scripts/yara-x-checkout.sh <dir>
set -eu
dir=$1
root=$(cd "$(dirname "$0")/.." && pwd)
version=$(sed -n 's/^## YARA-X \([0-9][0-9.]*\)$/\1/p' "$root/THIRD_PARTY_NOTICES.md" | head -n 1)
git clone --quiet --depth 1 --branch "v$version" https://github.com/VirusTotal/yara-x.git "$dir"
grep -v '^#' "$root/security/crate-overrides.txt" | while read -r crate want _; do
    [ -n "$crate" ] || continue
    # --precise also moves crates pinned to this one (wasmtime's internal crates).
    (cd "$dir" && cargo update --quiet -p "$crate" --precise "$want")
done
echo "YARA-X $version in $dir, crate overrides applied"
