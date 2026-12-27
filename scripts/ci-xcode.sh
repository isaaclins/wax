#!/usr/bin/env bash
# Prints the developer folder of the installed Xcode that CI builds with:
#
#   DEVELOPER_DIR="$(scripts/ci-xcode.sh)" make test
#
# The version comes from the workflow itself, so there is no second pin to
# forget. The full tests before a merge build with this one. With whatever
# Xcode was current instead, code that only the newer compiler accepts passed
# them and broke main on GitHub's runner (#1480).
#
# Fails when that Xcode isn't installed: another version's answer doesn't count.
# It also fails when the pin has fewer than three parts: setup-xcode reads 27.3 as
# any 27.3.x, so CI would move to 27.3.1 by itself while this one didn't (#1484).
# XCODE_FOLDER is the folder it looks in (default /Applications).
set -euo pipefail

folder="${XCODE_FOLDER:-/Applications}"
workflow="$(dirname "$0")/../.github/workflows/ci.yml"

pins="$(sed -nE "s/^[[:space:]]*xcode-version:[[:space:]]*['\"]?([^'\"[:space:]#]+).*/\1/p" "$workflow" | sort -u)"
if [[ ! "$pins" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "error: ci.yml doesn't name exactly one Xcode version with all three parts, like 27.3.0 (found: ${pins//$'\n'/, })" >&2
  exit 1
fi

found=()
for app in "$folder"/Xcode*.app; do
  [[ -f "$app/Contents/Info.plist" ]] || continue
  version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")" || continue
  # Xcode calls its x.y.0 just x.y.
  [[ "$version" =~ ^[0-9]+\.[0-9]+$ ]] && version="$version.0"
  if [[ "$version" == "$pins" ]]; then
    echo "$app/Contents/Developer"
    exit 0
  fi
  found+=("$version")
done

echo "error: CI builds with Xcode $pins, which isn't in $folder (found: ${found[*]:-none})." >&2
echo "Install it next to the current one, e.g. as Xcode_$pins.app: another version may accept code CI rejects." >&2
exit 1
