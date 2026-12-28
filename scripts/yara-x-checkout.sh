#!/bin/sh
# Checks out YARA-X at the version THIRD_PARTY_NOTICES.md was generated for
# and applies security/crate-overrides.txt to its Cargo.lock. The build, the
# audit, the SBOM and the notices all start from this, so they describe the
# same crates. The patched Cargo.lock must match the hash recorded in
# security/yara-x-cargo-lock.sha256: crates.io resolves `cargo update` at run
# time, and the hash makes sure every run gets exactly the reviewed lockfile.
# The tag must be the commit recorded in security/yara-x-commit.
#   scripts/yara-x-checkout.sh <dir>
set -eu
dir=$1
root=$(cd "$(dirname "$0")/.." && pwd)
version=$(sed -n 's/^## YARA-X \([0-9][0-9.]*\)$/\1/p' "$root/THIRD_PARTY_NOTICES.md" | head -n 1)
git -c advice.detachedHead=false clone --quiet --depth 1 --branch "v$version" https://github.com/VirusTotal/yara-x.git "$dir"
expected=$(sed -n "s/^$version \([0-9a-f]\{40\}\)\$/\1/p" "$root/security/yara-x-commit")
actual=$(git -C "$dir" rev-parse HEAD)
if [ "$actual" != "$expected" ]; then
    echo "error: the tag v$version of YARA-X is commit $actual," >&2
    echo "but security/yara-x-commit expects '${expected:-nothing}'." >&2
    echo "After a version update, compare it with the release and record the line: $version $actual" >&2
    exit 1
fi
lock="$dir/Cargo.lock"
grep -v '^#' "$root/security/crate-overrides.txt" | while read -r crate want _; do
    [ -n "$crate" ] || continue
    have=$(awk -v n="name = \"$crate\"" '$0 == n { getline; gsub(/version = |"/, ""); print }' "$lock")
    if [ -z "$have" ]; then
        echo "error: YARA-X $version does not lock $crate; remove its line from security/crate-overrides.txt." >&2
        exit 1
    fi
    for h in $have; do
        # An override must only ever raise a version: once YARA-X locks the
        # fix (or newer) itself, the line is obsolete and would downgrade.
        if [ "$(printf '%s\n%s\n' "$h" "$want" | sort -V | tail -n 1)" = "$h" ]; then
            echo "error: YARA-X $version already locks $crate $h (override $want); remove its line from security/crate-overrides.txt." >&2
            exit 1
        fi
    done
    # --precise also moves crates pinned to this one (wasmtime's internal crates).
    (cd "$dir" && cargo update --quiet -p "$crate" --precise "$want")
done
expected=$(sed -n "s/^$version \([0-9a-f]\{64\}\)\$/\1/p" "$root/security/yara-x-cargo-lock.sha256")
actual=$(shasum -a 256 "$lock" | cut -d ' ' -f 1)
if [ "$actual" != "$expected" ]; then
    echo "error: the patched Cargo.lock of YARA-X $version has SHA-256 $actual," >&2
    echo "but security/yara-x-cargo-lock.sha256 expects '${expected:-nothing}'." >&2
    echo "Review the changes (git -C $dir diff Cargo.lock), then record the line: $version $actual" >&2
    exit 1
fi
echo "YARA-X $version in $dir, crate overrides applied, Cargo.lock $actual"
