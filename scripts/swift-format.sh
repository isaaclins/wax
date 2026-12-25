#!/usr/bin/env bash
# `make format` and `make lint` run this, and so does CI's format check (#365),
# so all three look at the same files with the same configuration.
#
#   scripts/swift-format.sh lint     report every violation and exit non-zero
#   scripts/swift-format.sh format   rewrite the files in place
#
# SWIFT_FORMAT picks the binary. Otherwise a standalone install wins, then the
# copy inside the active Xcode toolchain. CI pins the version through the
# Swift container image in .github/workflows/ci.yml; when a local verdict
# differs from CI's, CI's version is the one that counts.
set -euo pipefail
cd "$(dirname "$0")/.."

mode="${1:-}"
case "$mode" in
  lint) args=(lint --strict) ;;
  format) args=(format --in-place) ;;
  *) echo "usage: $0 lint|format" >&2; exit 2 ;;
esac

swift_format="${SWIFT_FORMAT:-}"
if [ -z "$swift_format" ]; then
  swift_format="$(command -v swift-format 2>/dev/null || xcrun --find swift-format 2>/dev/null || true)"
fi
if [ -z "$swift_format" ]; then
  echo "swift-format not found. Install Xcode or run: brew install swift-format" >&2
  exit 1
fi

# Only files that haven't passed before are looked at. A verdict depends on nothing but the file,
# .swift-format and the tool, so a clean `lint --strict` leaves a hash of all three behind, shared by every
# checkout on this Mac; looking at the whole tree each time took 13 s of CPU. Failures are never
# remembered, so they are reported on every run. Delete the file to look at everything again.
clean="${TMPDIR:-/tmp}"
clean="${clean%/}/wax-swift-format-clean"
list="$(mktemp)"
trap 'rm -f "$list" "$list".*' EXIT
find Spotiglass SpotiglassTests -name '*.swift' -print0 >"$list"
if command -v shasum >/dev/null 2>&1; then sha=(shasum -a 256); else sha=(sha256sum); fi
# First line: the tool and the configuration. Then "<hash>  <file>" for every file.
fingerprint() {
  { "$swift_format" --version; ls -lL "$swift_format"; cat .swift-format; } 2>&1 | "${sha[@]}" | cut -d' ' -f1
  xargs -0 "${sha[@]}" <"$list"
}
fingerprint >"$list.now"
if [ -f "$clean" ] && [ "$(sed -n 1p "$clean")" = "$(sed -n 1p "$list.now")" ]; then
  # Exact lines only: a renamed or changed file has none, so it is checked.
  sed 1d "$list.now" | grep -vxFf <(sed 1d "$clean") >"$list.todo" || true
else
  sed 1d "$list.now" >"$list.todo"
fi
[ -s "$list.todo" ] || exit 0
cut -c67- "$list.todo" | tr '\n' '\0' \
  | xargs -0 "$swift_format" "${args[@]}" --parallel --configuration .swift-format
# Formatting isn't a lint verdict (lint has rules format can't fix), so only a clean lint is remembered.
if [ "$mode" = lint ]; then
  cp "$list.now" "$clean.$$" && mv -f "$clean.$$" "$clean"
fi
