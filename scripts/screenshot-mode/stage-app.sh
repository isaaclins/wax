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

# When an app appears that macOS hasn't seen, or goes away, Shortcuts reads all apps again and hands
# Spotlight its whole list of actions, about 240 items to index. Every copy under the screenshot id
# did both, because `stop` deletes it: about 40 times an hour on a busy day. So one small app that is
# never started stays beside the copy and keeps the checkout's id known to macOS until the checkout
# is deleted. macOS goes by the highest version it knows, so later copies no longer change the list.
keep_bundle_id() {
    local app; app="$(dirname "$dest")/Placeholder.app"
    local lsregister="${LSREGISTER:-/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister}"
    # Chained: `set -e` is off in here, as the caller asks for the result.
    grep -qsF "<string>$bundle_id</string>" "$app/Contents/Info.plist" || {
        mkdir -p "$app/Contents/MacOS" \
            && printf '#!/bin/sh\n# Holds the bundle id of the screenshot copies, see scripts/screenshot-mode/stage-app.sh.\n' \
                >"$app/Contents/MacOS/placeholder" \
            && chmod +x "$app/Contents/MacOS/placeholder" \
            && printf '{"CFBundleIdentifier":"%s","CFBundleName":"Wax screenshots","CFBundleExecutable":"placeholder","CFBundlePackageType":"APPL","CFBundleVersion":"999999","CFBundleShortVersionString":"999999"}' \
                "$bundle_id" | plutil -convert xml1 -o "$app/Contents/Info.plist" -
    } && "$lsregister" "$app"   # does nothing when macOS knows it already
}
[ "$bundle_id" = "$real_bundle_id" ] || keep_bundle_id \
    || echo "screenshots: could not keep $bundle_id registered; macOS will index this copy as a new app" >&2

rm -rf "$dest"
cp -R "$src" "$dest"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $bundle_id" "$dest/Contents/Info.plist"
"$signing" sign "$dest" || { rm -rf "$dest"; exit 1; }
