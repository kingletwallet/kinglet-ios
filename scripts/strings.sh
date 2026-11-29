#!/bin/bash
# Brings the String Catalogs in line with the code (db-41): App/Resources/Localizable.xcstrings
# for the app and KingletKit's own for the few texts the kit writes into the user's data.
# The Swift compiler lists every localizable string it sees (SWIFT_EMIT_LOC_STRINGS) and
# xcstringstool merges those lists into the catalogs, keeping translations and plural forms.
# Release, so Debug-only texts (previews, broadcast faults) stay out of the catalogs.
#
#   scripts/strings.sh                      update the catalogs
#   scripts/strings.sh --check [args…]      fail if they differ from the code, or if the
#                                           app has text outside its catalog (CI)
#
# Further arguments go to xcodebuild. DERIVED_DATA (default: a temporary folder) is where
# the build goes; CI passes its own.
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
CHECK=0
[ "${1:-}" = "--check" ] && { CHECK=1; shift; }

DD="${DERIVED_DATA:-$(mktemp -d)}"
cd "$REPO"
xcodebuild build -project Kinglet.xcodeproj -scheme Kinglet -configuration Release \
    -destination "generic/platform=iOS Simulator" -derivedDataPath "$DD" \
    SWIFT_EMIT_LOC_STRINGS=YES CODE_SIGNING_ALLOWED=NO "$@" -quiet

INTERMEDIATES="$DD/Build/Intermediates.noindex"
FAILED=0
sync() { # catalog, folder with the target's .stringsdata
    local catalog="$1" objects="$2" target="$1"
    local args=()
    while IFS= read -r f; do args+=(--stringsdata "$f"); done < <(find "$objects" -name '*.stringsdata' | sort)
    [ ${#args[@]} -gt 0 ] || { echo "no .stringsdata in $objects"; exit 1; }
    if [ "$CHECK" = 1 ]; then
        target="$(mktemp -d)/$(basename "$catalog")"
        cp "$catalog" "$target"
    fi
    xcrun xcstringstool sync "$target" "${args[@]}"
    if [ "$CHECK" = 1 ]; then
        if diff -u "$catalog" "$target"; then
            echo "$catalog: in line with the code"
        else
            echo "$catalog: differs from the code. Run scripts/strings.sh and commit the catalog."
            FAILED=1
        fi
    else
        echo "$catalog: updated"
    fi
}
sync App/Resources/Localizable.xcstrings \
    "$INTERMEDIATES/Kinglet.build/Release-iphonesimulator/Kinglet.build"
sync Packages/KingletKit/Sources/KingletKit/Resources/Localizable.xcstrings \
    "$INTERMEDIATES/KingletKit.build/Release-iphonesimulator/KingletKit.build"
[ "$CHECK" = 1 ] && { python3 "$REPO/scripts/strings-literals.py" || FAILED=1; }
exit $FAILED
