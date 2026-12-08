#!/bin/bash
# Fetches and builds what Kinglet needs that is not in this repository: bdk-swift with
# the BLAKE2b forks, at the commit pinned below. Run once after cloning, and again after
# changing the pin. Needs Xcode, rustup and git.
#
# Output: Vendor/xbt-bdk-ffi (ignored by git), which Packages/KingletKit uses as the
# local bdk-swift package.
set -euo pipefail

BDK_FFI_URL="https://github.com/kingletwallet/xbt-bdk-ffi"
# Branch kinglet. Its Cargo.toml pins rust-bitcoin, rust-miniscript and
# electrum-client by commit, and its Cargo.lock everything else.
BDK_FFI_REV="9dd878b37389596f09b91c5994bc89399f2ff3f5"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/Vendor/xbt-bdk-ffi"

if [ ! -d "$DEST/.git" ]; then
    git clone --quiet "$BDK_FFI_URL" "$DEST"
fi
git -C "$DEST" remote set-url origin "$BDK_FFI_URL"
git -C "$DEST" fetch --quiet origin "$BDK_FFI_REV"
git -C "$DEST" checkout --quiet --detach "$BDK_FFI_REV"
"$DEST/bdk-swift/build-xcframework-xbt.sh"
