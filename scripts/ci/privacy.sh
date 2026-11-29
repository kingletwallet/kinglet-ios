#!/bin/bash
# privacy.sh APP: checks that the privacy manifest declares every required-reason API the
# built binaries use. Apple rejects an upload whose binary calls one of these APIs without
# a declared reason, and a new dependency (or a new version of one) can start calling one
# without anyone noticing. Looks at the app's executable and every embedded framework,
# each against the PrivacyInfo.xcprivacy next to it, as shipped in the bundle.
#
# Found with nm (imported C functions, ObjC classes, Foundation constants) and the ObjC
# selector names. A category used but not declared fails; one declared but not seen is
# only printed, since Swift can reach an API in ways nm does not show.
# Categories and API names from Apple's "Describing use of required reason API".
set -uo pipefail
APP="${1:?usage: privacy.sh path/to/App.app}"

# category|C functions and classes (nm -u, without the leading _)|ObjC selectors
TABLE='FileTimestamp|stat fstat fstatat lstat getattrlist getattrlistbulk fgetattrlist getattrlistat NSURLCreationDateKey NSURLContentModificationDateKey NSFileCreationDate NSFileModificationDate|creationDate modificationDate fileModificationDate
SystemBootTime|mach_absolute_time|systemUptime
DiskSpace|statfs statvfs fstatfs fstatvfs getattrlist fgetattrlist getattrlistat NSURLVolumeAvailableCapacityKey NSURLVolumeAvailableCapacityForImportantUsageKey NSURLVolumeAvailableCapacityForOpportunisticUsageKey NSURLVolumeTotalCapacityKey NSFileSystemFreeSize NSFileSystemSize|volumeAvailableCapacity volumeTotalCapacity
ActiveKeyboards||activeInputModes
UserDefaults|OBJC_CLASS_$_NSUserDefaults|'

# check BINARY MANIFEST: prints what was found, returns 1 if something is undeclared.
check() {
    local bin="$1" manifest="$2" bad=0
    local syms sels declared
    syms="$(nm -u "$bin" 2>/dev/null | sed 's/^_//')"
    sels="$(otool -v -s __TEXT __objc_methname "$bin" 2>/dev/null)"
    declared=""
    [ -f "$manifest" ] && declared="$(/usr/bin/python3 -c '
import plistlib, sys
for e in plistlib.load(open(sys.argv[1], "rb")).get("NSPrivacyAccessedAPITypes", []):
    print(e["NSPrivacyAccessedAPIType"].removeprefix("NSPrivacyAccessedAPICategory"),
          ",".join(e.get("NSPrivacyAccessedAPITypeReasons", [])) or "none")' "$manifest")" ||
        { echo "$manifest: not a readable plist"; return 1; }

    echo "${bin#"$APP"/}:"
    while IFS='|' read -r cat funcs selectors; do
        local hits=""
        for f in $funcs; do
            grep -qxF "$f" <<<"$syms" && hits+=" $f"
        done
        for s in $selectors; do
            grep -qE "(^|[[:space:]])$s" <<<"$sels" && hits+=" -$s"
        done
        # UserDefaults also arrives through SwiftUI's @AppStorage and Swift overlays.
        [ "$cat" = UserDefaults ] && grep -q 'NSUserDefaults' <<<"$syms" && [ -z "$hits" ] && hits=" (Swift)"
        local reasons; reasons="$(awk -v c="$cat" '$1 == c { print $2 }' <<<"$declared")"
        if [ -n "$hits" ] && [ -z "$reasons" ]; then
            echo "  $cat: UNDECLARED, used by$hits"
            bad=1
        elif [ -n "$hits" ] && [ "$reasons" = none ]; then
            echo "  $cat: declared without a reason, used by$hits"
            bad=1
        elif [ -n "$hits" ]; then
            echo "  $cat: $reasons, used by$hits"
        elif [ -n "$reasons" ]; then
            echo "  $cat: $reasons, declared but not seen"
        fi
    done <<<"$TABLE"
    return "$bad"
}

[ -f "$APP/PrivacyInfo.xcprivacy" ] || { echo "$APP has no PrivacyInfo.xcprivacy"; exit 1; }
exe="$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$APP/Info.plist")" || exit 1
status=0
check "$APP/$exe" "$APP/PrivacyInfo.xcprivacy" || status=1
for fw in "$APP"/Frameworks/*.framework; do
    [ -d "$fw" ] || continue
    check "$fw/$(basename "$fw" .framework)" "$fw/PrivacyInfo.xcprivacy" || status=1
done
exit "$status"
