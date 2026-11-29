#!/bin/zsh
# One-time setup of the Neralo macOS user for scripts/testflight.sh. Run as neralo, from
# the clone that testflight.sh builds from:
#
#   zsh ~/kinglet/kinglet/scripts/neralo-setup.sh
#
# Installs Rust (rustup) and XcodeGen into neralo's own home, each checked against a hash,
# and makes git and Cargo fetch the private repositories with the read-only token kept in
# neralo's keychain. Nothing is taken from /opt/homebrew or another user's home: those
# belong to another account, and whatever builds the app here can sign as Neralo AB.
set -euo pipefail

[[ "$(id -un)" == neralo ]] || { echo "Run this as the user neralo."; exit 1; }
export PATH="/usr/bin:/bin:/usr/sbin:/sbin"

KINGLET="$HOME/kinglet"
mkdir -p "$KINGLET/bin" "$KINGLET/download"
chmod 700 "$KINGLET"

# XcodeGen 2.46.0, the release zip. The hash was taken from that release on 26 Nov 2026.
XCODEGEN_URL="https://github.com/yonaskolb/XcodeGen/releases/download/2.46.0/xcodegen.zip"
XCODEGEN_SHA256="4d9e34b62172d645eed6457cac13fc222569974098ef4ee9c3368bedf0196806"
if [[ ! -x "$KINGLET/xcodegen/bin/xcodegen" ]]; then
    curl --proto '=https' --tlsv1.2 -sSfL -o "$KINGLET/download/xcodegen.zip" "$XCODEGEN_URL"
    echo "$XCODEGEN_SHA256  $KINGLET/download/xcodegen.zip" | shasum -a 256 -c -
    rm -rf "$KINGLET/xcodegen"
    unzip -q "$KINGLET/download/xcodegen.zip" -d "$KINGLET"
fi
ln -sf "$KINGLET/xcodegen/bin/xcodegen" "$KINGLET/bin/xcodegen"
# XcodeGen looks for its setting presets in ../share beside the path it was started from,
# so the link in bin needs share beside it, or the project has no build settings at all.
ln -sfn "$KINGLET/xcodegen/share" "$KINGLET/share"

# rustup for aarch64 macOS, checked against the hash published beside it.
if [[ ! -x "$HOME/.cargo/bin/rustup" ]]; then
    BASE="https://static.rust-lang.org/rustup/dist/aarch64-apple-darwin"
    curl --proto '=https' --tlsv1.2 -sSfL -o "$KINGLET/download/rustup-init" "$BASE/rustup-init"
    EXPECTED="$(curl --proto '=https' --tlsv1.2 -sSfL "$BASE/rustup-init.sha256" | cut -d' ' -f1)"
    echo "$EXPECTED  $KINGLET/download/rustup-init" | shasum -a 256 -c -
    chmod +x "$KINGLET/download/rustup-init"
    "$KINGLET/download/rustup-init" -y --no-modify-path --profile minimal
fi

# Cargo fetches the forks with git, so it uses the token in the keychain.
mkdir -p "$HOME/.cargo"
grep -q "git-fetch-with-cli" "$HOME/.cargo/config.toml" 2>/dev/null ||
    printf '[net]\ngit-fetch-with-cli = true\n' >> "$HOME/.cargo/config.toml"
git config --global credential.helper osxkeychain

# Xcode must not be writable by another user, and must still be Apple's as shipped: it
# signs the app with Neralo's account. codesign and spctl are SIP-protected.
XCODE="/Applications/Xcode26.3.app"
if [[ "$(stat -f %Su "$XCODE")" != root ]]; then
    echo "Warning: $XCODE is owned by $(stat -f %Su "$XCODE"), not root. Ask for the chown command."
fi
/usr/bin/codesign --verify --deep --strict "$XCODE"
/usr/sbin/spctl -a -vv "$XCODE"

# A shell profile that loads Homebrew would put another user's tools first.
for f in "$HOME/.zprofile" "$HOME/.zshrc"; do
    if grep -q "brew shellenv" "$f" 2>/dev/null; then echo "Warning: remove brew shellenv from $f"; fi
done

echo "Setup done."
