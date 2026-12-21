#!/usr/bin/env bash
# Copies the built app to where screenshot mode runs it, under the bundle id it runs as, and signs
# the copy.
#
#   scripts/screenshot-mode/stage-app.sh <built.app> <staged.app> <bundle-id> <real-bundle-id>
#   scripts/screenshot-mode/stage-app.sh --check <bundle-id> <real-bundle-id>   only checks it could
#
# Every copy is signed with the identity my builds are signed with (scripts/signing.sh), so macOS
# recognises it from one run to the next: an ad hoc copy is a new app each time, and asks again for
# every permission it was given, removable-volume access included (#1272). Only without an identity
# is a copy signed ad hoc.
#
# macOS keeps one Media & Apple Music permission per bundle id, tied to the signature it was given
# to. My signed builds carry the Developer ID requirement. An ad-hoc copy under the real bundle id
# doesn't match it, so macOS asks again, and allowing that moves the permission to the ad-hoc copy:
# from then on every signed build is refused, test hosts already running included, and MusicKit
# fails with MusicTokenRequestError.unknown (#520). So a copy under the real bundle id is never
# staged without that identity.
set -euo pipefail

usage() { sed -n '5,6p' "$0" | sed 's/^# *//' >&2; exit 2; }
check_only=0
if [ "${1:-}" = "--check" ]; then
    [ $# -eq 3 ] || usage
    check_only=1 bundle_id="$2" real_bundle_id="$3"
else
    [ $# -eq 4 ] || usage
    src="$1" dest="$2" bundle_id="$3" real_bundle_id="$4"
fi

signing="$(dirname "$0")/../signing.sh"
identity="$("$signing" identity)"
if [ "$bundle_id" = "$real_bundle_id" ] && { [ -z "$identity" ] || [ "$identity" = "-" ]; }; then
    echo "screenshots: --with-apple-music needs the signing identity make build signs with." >&2
    echo "  An ad-hoc copy under $real_bundle_id would take over the signed app's Apple Music" >&2
    echo "  permission, and signed builds would lose Apple Music until it is allowed again." >&2
    exit 1
fi

if [ "$check_only" = 1 ]; then
    "$signing" check
    exit 0
fi

rm -rf "$dest"
cp -R "$src" "$dest"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $bundle_id" "$dest/Contents/Info.plist"
"$signing" sign "$dest" || { rm -rf "$dest"; exit 1; }
