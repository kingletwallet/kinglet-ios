#!/bin/zsh
# Builds Kinglet from a tag, signs it with Neralo AB's account and uploads it to App Store
# Connect for TestFlight. Run as the user neralo, after scripts/neralo-setup.sh:
#
#   zsh ~/kinglet/kinglet/scripts/testflight.sh v0.1.0
#
# The clone: git clone https://github.com/kingletwallet/kinglet-ios.git ~/kinglet/kinglet
#
# Who is trusted: the copy of this script that runs is the one from the last upload (or
# the first clone), which the user has already approved. It shows what the tag changes,
# in this repository and in the five it pins, using only git, and asks "yes" before
# anything from the tag is checked out or run. The changes are measured from the commit
# last uploaded, kept in ~/kinglet/uploaded.log, so moving a tag cannot shrink them.
# Before the first upload the user writes one line there by hand, "base <commit> <date>",
# for the reviewed commit the clone stands on, so the first release is measured from it.
# Nothing reaches outside testers on its own: automatic distribution is off in the
# external TestFlight groups, and a build is added to them by hand. The internal group
# (Neralo's own people) gets each build automatically: every upload is already approved
# by the "yes" below.
#
# Signing and upload need no Xcode account. Made once, as neralo, and kept only here:
# - an Apple Distribution certificate with its private key, in neralo's login keychain
# - an App Store profile for com.kingletwallet named "Kinglet App Store", installed
# - an App Store Connect team key with the App Manager role, as ~/kinglet/asc/AuthKey_<key ID>.p8
#   (mode 600), and the issuer ID on the one line of ~/kinglet/asc/issuer
set -euo pipefail
# The whole script is one block, read in full before it runs: the checkout below replaces
# this file, and zsh would otherwise go on reading the new one from the old offset.
{

[[ "$(id -un)" == neralo ]] || { echo "Run this as the user neralo."; exit 1; }
TAG="${1:?Usage: testflight.sh <tag>, e.g. v0.1.0}"

# Only neralo's own tools and those SIP protects; nothing from /opt/homebrew.
export PATH="$HOME/.cargo/bin:$HOME/kinglet/bin:/usr/bin:/bin:/usr/sbin:/sbin"
XCODE="/Applications/Xcode26.3.app"
export DEVELOPER_DIR="$XCODE/Contents/Developer"
TEAM_ID="ZPZTA4YNAF"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$HOME/kinglet"
LOG="$WORK/uploaded.log"
MIRRORS="$WORK/mirrors"
GITHUB="https://github.com/kingletwallet"
# Build numbers go on from the private repository's, whose last upload was 174.
BUILD_BASE=175
touch "$LOG"

[[ "$TEAM_ID" =~ "^[A-Z0-9]{10}$" ]] || { echo "TEAM_ID is not a team ID."; exit 1; }

# The upload key, checked before anything is fetched or built.
ASC="$WORK/asc"
KEYS=("$ASC"/AuthKey_*.p8(N))
(( ${#KEYS} == 1 )) || { echo "Put exactly one AuthKey_<key ID>.p8 in $ASC."; exit 1; }
KEY_PATH="${KEYS[1]}"
KEY_ID="${${KEY_PATH:t:r}#AuthKey_}"
[[ "$KEY_ID" =~ "^[A-Z0-9]{10}$" ]] || { echo "$KEY_PATH is not named AuthKey_<key ID>.p8."; exit 1; }
[[ "$(stat -f '%Su %Lp' "$KEY_PATH")" == "neralo 600" ]] || { echo "$KEY_PATH must be neralo's, mode 600."; exit 1; }
ISSUER_ID="$(tr -d '[:space:]' < "$ASC/issuer" 2>/dev/null || true)"
[[ "$ISSUER_ID" =~ "^[0-9a-f-]{36}$" ]] || { echo "Write the issuer ID in $ASC/issuer."; exit 1; }
security find-identity -v -p codesigning | grep -q "Apple Distribution: .*($TEAM_ID)" ||
    { echo "No Apple Distribution certificate for $TEAM_ID in the keychain."; exit 1; }

# Xcode signs with Neralo's account: wholly root-owned, and still sealed by Apple.
if [[ -n "$(find "$XCODE" ! -user root -print -quit)" ]]; then
    echo "Something in Xcode is not owned by root."; exit 1
fi
echo "Checking Xcode's seal, which takes a few minutes…"
/usr/bin/codesign --verify --deep --strict "$XCODE"

expired() {
    print -r -- "$1" | grep -qiE "401|403|authentication|could not read username" &&
        echo "GitHub refused. The repositories are public, so check that $GITHUB still has them."
}
fetch() { # repository directory, git fetch arguments…
    local dir="$1" out; shift
    if ! out="$(git -C "$dir" fetch --quiet "$@" 2>&1)"; then
        expired "$out" || print -r -- "$out"
        exit 1
    fi
}

# Without --force: a tag that already exists here is never moved.
git -C "$ROOT" remote set-url origin "$GITHUB/kinglet-ios"
fetch "$ROOT" --tags origin
COMMIT="$(git -C "$ROOT" rev-parse --verify --quiet "refs/tags/$TAG^{commit}")" || { echo "No tag $TAG."; exit 1; }
[[ -z "$(git -C "$ROOT" status --porcelain --untracked-files=no)" ]] || { echo "The clone has changes."; exit 1; }
if OLD="$(awk -v t="$TAG" '$1 == t { print $2 }' "$LOG")" && [[ -n "$OLD" && "$OLD" != "$COMMIT" ]]; then
    echo "$TAG was uploaded from $OLD and now points to $COMMIT. Refusing."; exit 1
fi
BASE="$(tail -1 "$LOG" | awk '{ print $2 }')"
VERSION="${TAG#v}"
BUILD="$(( BUILD_BASE + $(git -C "$ROOT" rev-list --count "$COMMIT") ))"

# The pinned commits of the five other repositories, read from a commit without running it.
pins() { # commit
    local c="$1"
    echo "xbt-bdk-ffi $(git -C "$ROOT" show "${c}:scripts/bootstrap.sh" | sed -n 's/^BDK_FFI_REV="\(.*\)"/\1/p')"
    # The package was FirecrestKit until 0.1.1, so an older base is read from there.
    local package
    package="$(git -C "$ROOT" show "${c}:Packages/KingletKit/Package.swift" 2>/dev/null ||
        git -C "$ROOT" show "${c}:Packages/FirecrestKit/Package.swift")"
    echo "blakeur $(print -r -- "$package" | sed -n 's/.*blakeur", revision: "\(.*\)").*/\1/p')"
}
rust_pins() { # bdk-ffi commit, in the bdk-ffi mirror
    local toml; toml="$(git -C "$MIRRORS/xbt-bdk-ffi.git" show "${1}:bdk-ffi/Cargo.toml")"
    for name in bitcoin miniscript electrum-client; do
        echo "xbt-rust-$name $(print -r -- "$toml" | sed -n "s/^$name = .*rev = \"\\(.*\\)\".*/\\1/p")"
    done
}
mirror() { # repository name
    local dir="$MIRRORS/$1.git"
    [[ -d "$dir" ]] || git clone --quiet --bare "$GITHUB/$1" "$dir"
    # Mirrors made before the move fetched from the old private repositories; their old
    # commits stay for the diff.
    git -C "$dir" remote set-url origin "$GITHUB/$1"
    fetch "$dir" origin "+refs/heads/*:refs/heads/*"
}
mkdir -p "$MIRRORS"

typeset -A NEW_PIN OLD_PIN
for line in "${(@f)$(pins "$COMMIT")}"; do NEW_PIN[${line%% *}]="${line#* }"; done
mirror xbt-bdk-ffi
for line in "${(@f)$(rust_pins "${NEW_PIN[xbt-bdk-ffi]}")}"; do NEW_PIN[${line%% *}]="${line#* }"; done
if [[ -n "$BASE" ]]; then
    for line in "${(@f)$(pins "$BASE")}"; do OLD_PIN[${line%% *}]="${line#* }"; done
    for line in "${(@f)$(rust_pins "${OLD_PIN[xbt-bdk-ffi]}")}"; do OLD_PIN[${line%% *}]="${line#* }"; done
fi

echo; echo "Kinglet $VERSION ($BUILD) from $TAG, kinglet $COMMIT"
if [[ -z "$BASE" ]]; then
    echo "First upload: no earlier commit to compare with."
    for repo in "${(@k)NEW_PIN}"; do printf "  %-26s %s\n" "$repo" "${NEW_PIN[$repo]}"; done
else
    echo; echo "kinglet since the last upload ($BASE):"
    git -C "$ROOT" --no-pager log --oneline "$BASE..$COMMIT"
    git -C "$ROOT" --no-pager diff --stat "$BASE..$COMMIT" | tail -1
    echo; echo "These two decide how the next release is reviewed. Read them in full:"
    git -C "$ROOT" --no-pager diff "$BASE..$COMMIT" -- scripts/testflight.sh scripts/neralo-setup.sh
    echo; echo "What runs while building:"
    git -C "$ROOT" --no-pager diff --stat "$BASE..$COMMIT" -- scripts project.yml \
        Packages/{Kinglet,Firecrest}Kit/Package.{resolved,swift}
    for repo in "${(@k)NEW_PIN}"; do
        local old="${OLD_PIN[$repo]:-}" new="${NEW_PIN[$repo]}"
        if [[ "$old" == "$new" ]]; then
            printf "  %-26s unchanged %s\n" "$repo" "$new"
            continue
        fi
        printf "  %-26s %s -> %s\n" "$repo" "$old" "$new"
        [[ "$repo" == xbt-bdk-ffi ]] || mirror "$repo"
        git -C "$MIRRORS/$repo.git" --no-pager log --oneline "$old..$new"
        if [[ "$repo" == xbt-bdk-ffi ]]; then
            git -C "$MIRRORS/$repo.git" --no-pager diff --stat "$old..$new" -- Cargo.lock bdk-ffi/Cargo.toml bdk-ffi/Cargo.lock bdk-ffi/build.rs bdk-swift
        fi
    done
fi

echo
read -r "ANSWER?Build and upload exactly this? Type yes: "
[[ "$ANSWER" == yes ]] || { echo "Nothing built."; exit 0; }

# From here on the tag's code runs, as approved above.
git -C "$ROOT" checkout --quiet --detach "$COMMIT"
"$ROOT/scripts/bootstrap.sh"
(cd "$ROOT" && xcodegen generate --quiet)
ARCHIVE="$WORK/archives/Kinglet-$VERSION-$BUILD.xcarchive"
rm -rf "$ARCHIVE"
xcodebuild archive -project "$ROOT/Kinglet.xcodeproj" -scheme Kinglet -configuration Release \
    -destination "generic/platform=iOS" -archivePath "$ARCHIVE" -scmProvider system \
    MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD" KINGLET_COMMIT="$COMMIT" \
    -quiet

PLIST="$ARCHIVE/Products/Applications/Kinglet.app/Info.plist"
BUILT="$(/usr/libexec/PlistBuddy -c "Print :KingletCommit" "$PLIST")"
[[ "$BUILT" == "$COMMIT" ]] || { echo "The archive says $BUILT, not $COMMIT."; exit 1; }

OPTIONS="$WORK/ExportOptions.plist"
cat > "$OPTIONS" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key><string>app-store-connect</string>
    <key>destination</key><string>upload</string>
    <key>signingStyle</key><string>manual</string>
    <key>signingCertificate</key><string>Apple Distribution</string>
    <key>provisioningProfiles</key>
    <dict><key>com.kingletwallet</key><string>Kinglet App Store</string></dict>
    <key>teamID</key><string>$TEAM_ID</string>
    <key>manageAppVersionAndBuildNumber</key><false/>
    <key>uploadSymbols</key><true/>
</dict>
</plist>
PLIST
xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportOptionsPlist "$OPTIONS" \
    -exportPath "$WORK/export" -authenticationKeyPath "$KEY_PATH" \
    -authenticationKeyID "$KEY_ID" -authenticationKeyIssuerID "$ISSUER_ID" -quiet
echo "$TAG $COMMIT $(date +%Y-%m-%d)" >> "$LOG"
echo "Uploaded $VERSION ($BUILD). It shows in TestFlight once Apple has processed it; add it to a group by hand."
exit 0
}
