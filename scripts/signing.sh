#!/usr/bin/env bash
# The one identity every local build that launches the app is signed with (#358, #1272).
#
#   scripts/signing.sh identity       prints it, or nothing when none is configured
#   scripts/signing.sh keychain       prints the keychain that holds it, or nothing
#   scripts/signing.sh check          fails, saying why, when it is configured but can't sign
#   scripts/signing.sh xcode-flags    the xcodebuild settings that sign with it
#   scripts/signing.sh sign <path>    signs <path> with it (ad hoc only when none is configured)
#
# An ad hoc signature's designated requirement is the cdhash of that one build:
#
#   designated => cdhash H"94d1..."
#
# so to macOS every build is a different app, and nothing it was allowed is remembered: the
# keychain asks for the Spotify login again (#358), Apple Music is asked again (#520), and a build
# in a checkout on an external drive asks for "files on a removable volume" on every launch, while
# a test run or screenshot mode that nobody answers just waits (#1272). With a certificate the
# requirement names the identifier and the certificate, which stay the same from build to build.
#
# The identity is LOCAL_SIGN_IDENTITY when it's set (a SHA-1 or a name; `-` asks for ad hoc on
# purpose), else the first Developer ID Application, else Apple Development, else the self-signed
# "Spotiglass Local Dev" from scripts/create-local-signing-identity.sh. With none of them, local
# builds stay ad hoc as before, so contributors need no certificate.
set -euo pipefail

# The awk reads the whole listing: exiting at the first match closes the pipe while `security` is
# still writing, and under pipefail its SIGPIPE ends the script with 141 (#1023).
first_identity() {
    security find-identity $1 -p codesigning 2>/dev/null \
        | awk -v want="$2" '!found && index($0, want) { print $2; found = 1 }' || true
}

identity() {
    if [ -n "${LOCAL_SIGN_IDENTITY+set}" ]; then
        printf '%s\n' "$LOCAL_SIGN_IDENTITY"
        return
    fi
    local id
    id="$(first_identity -v 'Developer ID Application')"
    [ -n "$id" ] || id="$(first_identity -v 'Apple Development')"
    [ -n "$id" ] || id="$(first_identity '' '"Spotiglass Local Dev"')"
    [ -z "$id" ] || printf '%s\n' "$id"
}

# The keychain in the search list that holds the identity. codesign is pointed at it, because the
# same certificate can sit in more than one keychain, and a build that searched another one could
# pick a copy without its private key.
keychain() {
    local id="$1" kc
    [ -n "$id" ] && [ "$id" != "-" ] || return 0
    if [ -n "${LOCAL_SIGN_KEYCHAIN:-}" ]; then
        printf '%s\n' "$LOCAL_SIGN_KEYCHAIN"
        return
    fi
    # Each listing is read whole before it is searched. `security ... | grep -q` under pipefail
    # fails whenever grep stops at its match while `security` is still writing (SIGPIPE, as in
    # #1023), so the keychain that holds the identity read as one that doesn't.
    local keychains listing
    keychains="$(security list-keychains -d user 2>/dev/null || true)"
    while IFS= read -r kc; do
        kc="$(printf '%s' "$kc" | sed -e 's/^[[:space:]]*"//' -e 's/"[[:space:]]*$//')"
        [ -n "$kc" ] || continue
        listing="$(security find-identity -p codesigning "$kc" 2>/dev/null || true)"
        if [[ "$listing" == *"$id"* ]]; then
            printf '%s\n' "$kc"
            return
        fi
    done <<<"$keychains"
}

# Signs with the identity, or says why it can't. A locked keychain still lists its identities, so
# only signing shows whether the identity can be used.
sign() {
    local id="$1" kc="$2" target="$3" out
    local args=(--force --deep --timestamp=none --sign "$id")
    [ -z "$kc" ] || args+=(--keychain "$kc")
    if ! out="$(codesign "${args[@]}" "$target" 2>&1)"; then
        echo "signing with $id failed:" >&2
        echo "$out" >&2
        if [ "$id" != "-" ]; then
            echo "  A locked keychain fails with errSecInternalComponent: unlock it first" >&2
            echo "  (security unlock-keychain \"${kc:-<keychain>}\"). LOCAL_SIGN_IDENTITY=- builds ad hoc on" >&2
            echo "  purpose, and macOS then asks for its permissions again after every build." >&2
        fi
        return 1
    fi
}

id="$(identity)"
case "${1:-}" in
    identity)
        [ -z "$id" ] || printf '%s\n' "$id"
        ;;
    keychain)
        keychain "$id"
        ;;
    check)
        [ -n "$id" ] && [ "$id" != "-" ] || exit 0
        probe="$(mktemp -d)"
        trap 'rm -rf "$probe"' EXIT
        cp /usr/bin/true "$probe/probe"
        sign "$id" "$(keychain "$id")" "$probe/probe"
        ;;
    xcode-flags)
        # One setting per line, for scripts that call xcodebuild themselves:
        #   while IFS= read -r f; do flags+=("$f"); done < <(scripts/signing.sh xcode-flags)
        if [ -z "$id" ]; then
            echo "CODE_SIGNING_ALLOWED=NO"
        else
            echo "CODE_SIGN_STYLE=Manual"
            echo "CODE_SIGN_IDENTITY=$id"
            kc="$(keychain "$id")"
            # Xcode splits this setting at spaces like a shell; the quotes keep a keychain path
            # with a space in it one argument.
            [ -z "$kc" ] || printf 'OTHER_CODE_SIGN_FLAGS=--keychain="%s"\n' "$kc"
        fi
        ;;
    sign)
        [ $# -eq 2 ] || { echo "usage: scripts/signing.sh sign <path>" >&2; exit 2; }
        sign "${id:--}" "$(keychain "$id")" "$2"
        ;;
    *)
        sed -n '4,8p' "$0" | sed 's/^# *//' >&2
        exit 2
        ;;
esac
