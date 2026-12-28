#!/bin/sh
# Builds the YARA-X C API from source at the version THIRD_PARTY_NOTICES.md
# was generated for, with security/crate-overrides.txt applied, and installs it,
# together with Homebrew's libmagic, into one prefix that Package.swift and the
# Makefile use via HOMEBREW_PREFIX. Release builds therefore never depend on
# which bottle Homebrew offers. The prefix keeps the recorded Cargo.lock hash
# as a stamp; a library built from another lockfile (an older prefix, a cache
# from before an override) is rebuilt instead of reused.
#   scripts/build-yara-x.sh <prefix>
set -eu
prefix=$1
cd "$(dirname "$0")/.."
version=$(sed -n 's/^## YARA-X \([0-9][0-9.]*\)$/\1/p' THIRD_PARTY_NOTICES.md | head -n 1)
want=$(grep -v '^#' security/yara-x-cargo-lock.sha256)
stamp="$prefix/share/hexwerk/yara-x-cargo-lock.sha256"
if [ ! -f "$prefix/lib/libyara_x_capi.a" ] || [ "$(cat "$stamp" 2>/dev/null)" != "$want" ]; then
    src=$(mktemp -d)
    scripts/yara-x-checkout.sh "$src/yara-x"
    # Does nothing if this version is already installed.
    cargo install cargo-c --version 0.10.28+cargo-0.101.0 --locked --quiet
    (cd "$src/yara-x" && cargo cinstall --locked --release -p yara-x-capi --prefix "$prefix" --libdir "$prefix/lib")
    rm -rf "$src"
    mkdir -p "$(dirname "$stamp")"
    echo "$want" > "$stamp"
fi
brew_prefix=$(brew --prefix)
mkdir -p "$prefix/include" "$prefix/lib" "$prefix/share/misc"
ln -sf "$brew_prefix/include/magic.h" "$prefix/include/magic.h"
ln -sf "$brew_prefix/lib/libmagic.a" "$prefix/lib/libmagic.a"
ln -sf "$brew_prefix/share/misc/magic.mgc" "$prefix/share/misc/magic.mgc"
echo "YARA-X $version and libmagic in $prefix"
