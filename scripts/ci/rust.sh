#!/bin/bash
# CI job "rust" (Linux): the test suites of the forks, at the commits Kinglet builds with.
# bootstrap.sh pins bdk-ffi; bdk-ffi's [patch.crates-io] pins rust-bitcoin, rust-miniscript
# and electrum-client. miniscript and electrum-client depend on crates.io's bitcoin, so
# they are tested with the bitcoin fork patched in, as bdk-ffi builds them; miniscript does
# not even compile without it.
#
# Dependencies are fetched first, then every test suite runs in its own network namespace
# with only loopback, so no test can reach a public server (electrum-client's live tests
# default to one).
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
# shellcheck source=lib.sh
source "$HERE/lib.sh"
W="$CI_HOME/work"
mkdir -p "$W"

offline() {
    unshare --map-root-user --net sh -c 'ip link set lo up && exec "$@"' sh "$@"
}

BDK_FFI_REV="$(sed -n 's/^BDK_FFI_REV="\([0-9a-f]\{40\}\)"$/\1/p' "$REPO/scripts/bootstrap.sh")"
step checkout-bdk-ffi checkout https://github.com/kingletwallet/xbt-bdk-ffi "$BDK_FFI_REV" "$W/xbt-bdk-ffi" || exit 1

pin() {  # pin CRATE: "URL REV" from bdk-ffi's [patch.crates-io]
    sed -n "s|^$1 = { git = \"\(https://github.com/kingletwallet/[a-z-]*\)\", rev = \"\([0-9a-f]\{40\}\)\" }$|\1 \2|p" \
        "$W/xbt-bdk-ffi/bdk-ffi/Cargo.toml"
}
read -r BTC_URL BTC_REV < <(pin bitcoin)
read -r MS_URL MS_REV < <(pin miniscript)
read -r EC_URL EC_REV < <(pin electrum-client)
[ -n "${BTC_REV:-}" ] && [ -n "${MS_REV:-}" ] && [ -n "${EC_REV:-}" ] ||
    { echo "could not read the fork pins from bdk-ffi/Cargo.toml"; exit 1; }
PATCH_BTC=(--config "patch.crates-io.bitcoin.git=\"$BTC_URL\"" --config "patch.crates-io.bitcoin.rev=\"$BTC_REV\"")

# rust-bitcoin: its own workspace, with the versions upstream tests against.
if step checkout-rust-bitcoin checkout "$BTC_URL" "$BTC_REV" "$W/xbt-rust-bitcoin"; then
    cd "$W/xbt-rust-bitcoin" && cp Cargo-recent.lock Cargo.lock
    step fetch-rust-bitcoin cargo fetch --locked &&
        step test-rust-bitcoin offline cargo test --offline --locked --workspace
fi

# miniscript and electrum-client keep no lock of their own. They start from bdk-ffi's, so
# a crate the app also builds is tested at the app's version; cargo resolves only the rest.
# Without it, secp256k1 0.29.100 (13 Nov) broke a test the app never runs into.
#
# rust-miniscript: the library and its tests, not bitcoind-tests (downloads bitcoind).
if step checkout-rust-miniscript checkout "$MS_URL" "$MS_REV" "$W/xbt-rust-miniscript"; then
    cd "$W/xbt-rust-miniscript" && cp "$W/xbt-bdk-ffi/bdk-ffi/Cargo.lock" Cargo.lock
    step fetch-rust-miniscript cargo "${PATCH_BTC[@]}" fetch &&
        step test-rust-miniscript offline cargo "${PATCH_BTC[@]}" test --offline --package miniscript
fi

# electrum-client: the raw_client tests all talk to a live server; skipped, and pointed at
# a closed local port in case one is missed.
if step checkout-electrum-client checkout "$EC_URL" "$EC_REV" "$W/xbt-rust-electrum-client"; then
    cd "$W/xbt-rust-electrum-client" && cp "$W/xbt-bdk-ffi/bdk-ffi/Cargo.lock" Cargo.lock
    step fetch-electrum-client cargo "${PATCH_BTC[@]}" fetch &&
        step test-electrum-client offline env TEST_ELECTRUM_SERVER=127.0.0.1:1 \
            cargo "${PATCH_BTC[@]}" test --offline --lib -- --skip raw_client::
fi

# bdk-ffi: exactly what bootstrap.sh builds from (its Cargo.lock, its rust-toolchain.toml),
# without the default features (Esplora, compact block filters), as the app is built.
cd "$W/xbt-bdk-ffi/bdk-ffi"
step fetch-bdk-ffi cargo fetch --locked &&
    step test-bdk-ffi offline cargo test --offline --locked --no-default-features

exit "$FAILED"
