#!/usr/bin/env bash
# Screenshot mode: run the real app against a local Spotify stand-in and capture its windows.
# No Spotify account, Premium, Keychain item or audio driver is used. See docs/screenshots.md.
#
#   scripts/screenshots.sh start [--light] [--now-playing "Title"] [--with-apple-music] [--release]
#                                [--long-playlist N] [--look JSON]    build, start mock, launch app
#   scripts/screenshots.sh resize [rounds] [steps] [max-ms-per-step]  time resizes like a window manager
#   scripts/screenshots.sh drags                                      real drags onto sidebar playlists and the Library, checked
#   scripts/screenshots.sh restore [rounds]                           a launch in the background after a killed run shows a window
#   scripts/screenshots.sh shot <name> [window-title]                 capture a window to $SHOTS_DIR/<name>.png
#   scripts/screenshots.sh key <keycode> [cmd] [shift] [alt] [ctrl]    press a shortcut, e.g. `key 40 cmd` = ⌘K
#   scripts/screenshots.sh appearance <light|dark>                    switch the macOS appearance live
#   scripts/screenshots.sh stop                                       quit app, stop mock, remove all state
#   scripts/screenshots.sh mock-pid                                   print the process of this checkout's running mock
#
# The app runs behind your other windows and several checkouts can run at once: `shot` and `key`
# reach only this checkout's app. cliclick uses the real pointer and keyboard, so bring the app forward first.
set -euo pipefail

cd -P "$(dirname "$0")/.."   # the real path, as macOS lists the app under it: through a link app_pid never found it
ROOT="$PWD"
WORK="$ROOT/build/screenshot-mode"
SHOTS_DIR="${SHOTS_DIR:-$WORK/shots}"
# Checkouts run side by side: each has its own bundle id, and `start` picks a free port for its mock.
PORT="${SPOTIGLASS_MOCK_PORT:-$(cat "$WORK/mock.port" 2>/dev/null || true)}"
# A separate bundle id keeps the run's UserDefaults out of the real app's domain; the fake home
# keeps settings, caches and logs out of ~/Library.
BUNDLE_ID="com.isaaclins.spotiglass.screenshots.$(printf '%s' "$ROOT" | shasum | cut -c1-12)"
APP="$WORK/Wax.app"
# On the startup disk, one per checkout: with the checkout on an external drive, macOS holds the
# app's first write there until someone answers "would like to access files on a removable
# volume", and asks again for every new build. The app then sat at launch with no window and the
# latency test waited 5 minutes for nothing (#1230).
SYSTEM_WORK="${TMPDIR:-/tmp}"
SYSTEM_WORK="${SYSTEM_WORK%/}/wax-screenshot-mode-$(printf '%s' "$ROOT" | shasum | cut -c1-12)"
FAKE_HOME="$SYSTEM_WORK/home"
WINDOW_FRAME="${WINDOW_FRAME:-120, 80, 1320, 860}"   # x, y, width, height in points

usage() { sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }

# --with-apple-music runs under the real bundle id (MusicKit issues its developer token for that id
# only), so the real app's defaults domain is saved at start and put back at stop.
REAL_BUNDLE_ID="com.isaaclins.spotiglass"
# What start and appearance change outside the app's own sandbox (the real app's defaults, the macOS
# appearance) is per Mac, not per checkout, so its backups live outside the build folder, where
# wiping build/ can't lose them. The checkout that saves the first backup owns them until its stop
# puts them back: other checkouts can't change either setting meanwhile, and their stop leaves the
# backups alone. Once the owner's folder is gone, any checkout takes them over.
STATE_DIR="$HOME/Library/Application Support/Spotiglass Screenshot Mode"
STATE_OWNER="$STATE_DIR/owner"
REAL_DEFAULTS_BACKUP="$STATE_DIR/real-defaults.plist"
REAL_DEFAULTS_MARKER="$STATE_DIR/real-defaults.saved"
SERVICES_SUITE="com.isaaclins.spotiglass.screenshots.services"

# Never `| head` or `| grep -q` here: under pipefail the writer's SIGPIPE when they stop reading
# early fails the pipe with 141, and an assignment from it ends the script (#1023).
app_pid() { pgrep -f "$APP/Contents/MacOS/Wax" | sed -n 1p; }
# The mock's process, or nothing when it isn't running. mock.pid alone doesn't say: once the mock is
# gone, macOS can give its number to any other process, and `stop` would kill that one (#1327). So
# the process has to be the mock, started with this checkout's cache.
mock_pid() {
    local pid command
    pid="$(cat "$WORK/mock.pid" 2>/dev/null)" || return 0
    [[ "$pid" =~ ^[1-9][0-9]*$ ]] || return 0
    # In a UTF-8 locale: in the C one, ps rewrites every accented letter of the checkout's path.
    command="$(LC_ALL=en_US.UTF-8 ps -ww -o command= -p "$pid" 2>/dev/null)" || return 0
    if [[ "$command" == *"mock_spotify.py --port "*" --cache $(mock_cache)"* ]]; then echo "$pid"; fi
}
# With symlinks resolved, so it reads the same whichever path the checkout was entered by.
mock_cache() { echo "$(cd "$WORK" && pwd -P)/library-cache.json"; }
# Stops when another checkout owns the backups.
refuse_if_owned_elsewhere() {
    local owner; owner="$(state_owner)"
    if [ -n "$owner" ] && [ "$owner" != "$ROOT" ]; then
        echo "screenshots: the run in $owner has changed the real app's defaults or the macOS" \
            "appearance; run 'stop' there first" >&2
        exit 1
    fi
}
# Makes this checkout the backups' owner, or stops when another checkout owns them.
claim_state() {
    refuse_if_owned_elsewhere
    mkdir -p "$STATE_DIR"
    echo "$ROOT" >"$STATE_OWNER"
}
# True only when the defaults domain list loads and doesn't name the real app's domain.
real_defaults_absent() {
    local domains
    domains="$(defaults domains 2>/dev/null)" || return 1
    domains=", ${domains//$'\n'/ }, "   # "a, b, c" -> ", a, b, c, "
    [[ "$domains" != *", $REAL_BUNDLE_ID, "* ]]
}
# Gives up ownership once no backup is left to put back.
release_state_if_unused() {
    if [ ! -f "$REAL_DEFAULTS_MARKER" ] && [ ! -f "$APPEARANCE_BACKUP" ]; then
        rm -f "$STATE_OWNER"
        rmdir "$STATE_DIR" 2>/dev/null || true
    fi
}
# The checkout that owns the backups, empty when none does or its folder was deleted.
state_owner() {
    local owner; owner="$(cat "$STATE_OWNER" 2>/dev/null || true)"
    if [ -n "$owner" ] && [ -d "$owner" ]; then (cd -P "$owner" && pwd); fi
}

# Prints "<windowID> <title>" for each on-screen window of the screenshot app, largest first.
windows() {
    local pid; pid="$(app_pid)"
    [ -n "$pid" ] || { echo "screenshots: app is not running" >&2; return 1; }
    cat > "$WORK/windows.swift" <<'SWIFT'
import CoreGraphics
let pid = Int(CommandLine.arguments[1])!
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as! [[String: Any]]
let mine = list.filter { ($0[kCGWindowOwnerPID as String] as? Int) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }
for w in mine.sorted(by: { area($0) > area($1) }) {
    print(w[kCGWindowNumber as String] as! Int, w[kCGWindowName as String] as? String ?? "")
}
func area(_ w: [String: Any]) -> Double {
    let b = w[kCGWindowBounds as String] as! [String: Double]
    return b["Width"]! * b["Height"]!
}
SWIFT
    swift "$WORK/windows.swift" "$pid"
}

start() {
    local scheme="dark" now_playing="" apple_music=0 configuration="Debug" long_playlist="" look=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --light) scheme="light" ;;
            --now-playing) now_playing="$2"; shift ;;
            --with-apple-music) apple_music=1 ;;
            --release) configuration="Release" ;;
            --long-playlist) long_playlist="$2"; shift ;;
            --look) look="$2"; shift ;;
            *) usage ;;
        esac
        shift
    done
    # Checked before anything starts: AppleScript only reads the frame once the app runs.
    if ! [[ "$WINDOW_FRAME" =~ ^\ *-?[0-9]+\ *,\ *-?[0-9]+\ *,\ *[1-9][0-9]*\ *,\ *[1-9][0-9]*\ *$ ]]; then
        echo "screenshots: WINDOW_FRAME must be 'x, y, width, height' in whole points, got '$WINDOW_FRAME'" >&2
        exit 1
    fi
    # Checked before the build too: a look that isn't a JSON object would make the settings file
    # unreadable, and the app would start with every setting at its default instead.
    if [ -n "$look" ] && ! printf '%s' "$look" | python3 -c 'import json, sys; sys.exit(not isinstance(json.load(sys.stdin), dict))' 2>/dev/null; then
        echo "screenshots: --look must be a JSON object, e.g. '{\"colors\":[{\"hue\":0.6,\"reach\":0.5}]}'" >&2
        exit 1
    fi
    [ -z "$(app_pid)" ] || { echo "screenshots: already running; run 'stop' first" >&2; exit 1; }
    [ -n "${SPOTIGLASS_MOCK_PORT:-}" ] \
        || PORT="$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
    # Another checkout's mock on the same port would answer the mock's health check, and the app
    # would show that library instead (without --long-playlist, say).
    if curl -sf "http://127.0.0.1:$PORT/health" >/dev/null 2>&1; then
        echo "screenshots: port $PORT is taken (another checkout's run, or a stand-in left over here: run stop); set SPOTIGLASS_MOCK_PORT for another port" >&2; exit 1
    fi
    if [ "$apple_music" = 1 ]; then
        # Refuse before the build. The backups are claimed only once the copy is staged, so a run
        # refused on the way never holds them until `stop`.
        scripts/screenshot-mode/stage-app.sh --check "$REAL_BUNDLE_ID" "$REAL_BUNDLE_ID"
        refuse_if_owned_elsewhere
    fi
    mkdir -p "$WORK" "$SHOTS_DIR"
    echo "$PORT" >"$WORK/mock.port"

    echo "==> building $configuration app"
    if [ "$configuration" = "Release" ]; then
        # Timings (see `resize`) are only meaningful in the build people run.
        # Signed like `make build` (scripts/signing.sh): an ad hoc build is a new app to macOS each
        # time, so it would ask for its permissions again on every run (#1272).
        scripts/signing.sh check
        local sign_flags=() flag
        while IFS= read -r flag; do sign_flags+=("$flag"); done < <(scripts/signing.sh xcode-flags)
        xcodebuild -project Spotiglass.xcodeproj -scheme Spotiglass -configuration Release \
            -destination 'platform=macOS' -derivedDataPath build/DerivedData "${sign_flags[@]}" build \
            >"$WORK/build.log" 2>&1 || { tail -30 "$WORK/build.log"; exit 1; }
    else
        make build >"$WORK/build.log" 2>&1 || { tail -30 "$WORK/build.log"; exit 1; }
    fi

    local bundle_id="$BUNDLE_ID"
    [ "$apple_music" = 0 ] || bundle_id="$REAL_BUNDLE_ID"
    echo "==> staging $APP ($bundle_id)"
    scripts/screenshot-mode/stage-app.sh "build/DerivedData/Build/Products/$configuration/Wax.app" "$APP" \
        "$bundle_id" "$REAL_BUNDLE_ID"
    if [ "$apple_music" = 1 ]; then
        claim_state
        if [ ! -f "$REAL_DEFAULTS_MARKER" ]; then
            rm -f "$REAL_DEFAULTS_BACKUP"
            # The marker says what `stop` puts back: "absent" (no defaults yet, so deleting the
            # run's restores them) or "saved" (the backup file). A domain that exists but can't be
            # exported stops the run here, before the app could write into it. A failed read alone
            # doesn't prove they're absent: only a domain list that loads and leaves it out does.
            if ! defaults read "$REAL_BUNDLE_ID" >/dev/null 2>&1 && real_defaults_absent; then
                echo absent >"$REAL_DEFAULTS_MARKER"
            elif defaults export "$REAL_BUNDLE_ID" "$REAL_DEFAULTS_BACKUP" >/dev/null 2>&1 \
                && [ -s "$REAL_DEFAULTS_BACKUP" ]; then
                echo saved >"$REAL_DEFAULTS_MARKER"
            else
                rm -f "$REAL_DEFAULTS_BACKUP"
                release_state_if_unused
                rm -rf "$APP"
                echo "screenshots: could not back up the real app's defaults ($REAL_BUNDLE_ID); nothing was started" >&2
                exit 1
            fi
        fi
    fi

    # Built here, not in the heredoc: bash drops the quotes inside ${look:+...} there, which wrote
    # `look:` unquoted and made the whole file unreadable.
    local look_entry=""
    [ -z "$look" ] || look_entry=", \"look\": $look"
    echo "==> seeding settings ($scheme)"
    rm -rf "$FAKE_HOME"
    mkdir -p "$FAKE_HOME/Library/Application Support/Spotiglass"
    # Empty keybind metadata makes the app seed its default shortcuts (⌘K and friends).
    # The EQ shows the Electronic preset; screenshot mode never touches the Mac's sound.
    cat >"$FAKE_HOME/Library/Application Support/Spotiglass/settings.json" <<JSON
{
  "version": 2, "keybinds": [], "seededKeybindCommands": [],
  "appearance": { "colorScheme": "$scheme", "language": "en"$look_entry },
  "equalizer": { "enabled": true, "activePresetName": "Electronic", "preamp": -1,
                 "bands": [4, 3, 1, 0, -2, 2, 1, 1, 3, 4], "userPresets": [] }
}
JSON

    echo "==> starting mock on 127.0.0.1:$PORT"
    python3 scripts/screenshot-mode/mock_spotify.py --port "$PORT" --cache "$(mock_cache)" \
        ${now_playing:+--now-playing "$now_playing"} ${long_playlist:+--long-playlist "$long_playlist"} >"$WORK/mock.log" 2>&1 &
    echo $! >"$WORK/mock.pid"
    for _ in $(seq 1 120); do
        curl -sf "http://127.0.0.1:$PORT/health" >/dev/null && break
        kill -0 "$(cat "$WORK/mock.pid")" 2>/dev/null || { cat "$WORK/mock.log"; exit 1; }
        sleep 0.5
    done

    echo "==> launching"
    # -spotify.clientID goes to the argument domain: read by the app, never persisted.
    # --with-apple-music: the service switcher may add the real Apple Music (MusicKit, the system
    # permission prompt and your own library) next to the Spotify stand-in.
    # -ApplePersistenceIgnoreState YES (argument domain too; what Xcode's "Launch application without
    # state restoration" passes) starts the app without the windows an earlier run left for macOS to
    # restore (#1273). `stop` ends the app with a signal, so a run that went behind another app leaves
    # its windows saved, and the next launch's open event goes to restoring them instead of opening
    # a new main window. Until #1311 Wax's restore gave back no window, so a launch that stayed
    # behind (`open -g`) ran with none at all. Screenshot mode wants a fresh window anyway; `restore`
    # checks the restore itself.
    # -g: behind whatever is in front, so a run takes nobody's keyboard.
    open -n -g --env "SPOTIGLASS_MOCK_BASE=http://127.0.0.1:$PORT" --env "CFFIXED_USER_HOME=$FAKE_HOME" \
        --env "SPOTIGLASS_SCREENSHOT_APPLE_MUSIC=$apple_music" \
        ${WAX_LATENCY_PROBE:+--env "WAX_LATENCY_PROBE=$WAX_LATENCY_PROBE"} \
        ${WAX_LATENCY_ONLY:+--env "WAX_LATENCY_ONLY=$WAX_LATENCY_ONLY"} \
        "$APP" --args -spotify.clientID screenshot-mode -ApplePersistenceIgnoreState YES
    # Should a launch still come up without a window, the reopen a Dock click sends brings one
    # (#1260). With the saved state ignored that isn't expected any more, so it says so loudly.
    if ! wait_for_window && [ -n "$(app_pid)" ]; then
        echo "screenshots: the app shows no window after 30 s; reopening it as a Dock click does (not expected since #1273)" >&2
        open -a "$APP"
        wait_for_window || true
    fi
    if [ -z "$(app_pid)" ] || [ -z "$(windows 2>/dev/null)" ]; then
        echo "screenshots: the app still shows no window" >&2
    else
        osascript -e "tell application \"System Events\" to tell (first process whose unix id is $(app_pid))
            set {x, y, w, h} to {$WINDOW_FRAME}
            set position of window 1 to {x, y}
            set size of window 1 to {w, h}
        end tell" >/dev/null || echo "screenshots: could not place the window (no Accessibility access?); it keeps its size" >&2
    fi
    sleep 4   # let the library, artwork and player bar settle
    echo "running. capture with: $0 shot <name>"
}

# Up to 30 s for the app to show a window.
wait_for_window() {
    for _ in $(seq 1 60); do
        [ -n "$(app_pid)" ] && [ -n "$(windows 2>/dev/null)" ] && return 0
        sleep 0.5
    done
    return 1
}

# Captures the largest app window, or the first one whose title contains $2.
shot() {
    [ $# -ge 1 ] || usage
    local name="$1" match="${2:-}" id
    mkdir -p "$SHOTS_DIR"
    if [ -n "$match" ]; then
        id="$(windows | { grep -F -- "$match" || true; } | sed -n 1p | cut -d' ' -f1)"
    else
        id="$(windows | sed -n 1p | cut -d' ' -f1)"
    fi
    [ -n "$id" ] || { echo "screenshots: no matching window" >&2; exit 1; }
    screencapture -x -o -l "$id" "$SHOTS_DIR/$name.png"
    echo "$SHOTS_DIR/$name.png"
}

# Posts a real key event (with its virtual key code) so the app's keymap sees it; typed text
# from other tools often lacks the key code. Modifiers are pressed and released explicitly so
# none stays held afterwards.
key() {
    [ $# -ge 1 ] || usage
    # Checked here: the helper reads them unchecked and would crash on anything else.
    if ! [[ "$1" =~ ^[0-9]+$ ]] || [ "${#1}" -gt 5 ] || [ "$1" -gt 65535 ]; then
        echo "screenshots: key needs a numeric key code (0-65535), e.g. 'key 40 cmd' for ⌘K; got '$1'" >&2
        exit 1
    fi
    local modifier
    for modifier in "${@:2}"; do
        case "$modifier" in
            cmd|shift|alt|ctrl) ;;
            *) echo "screenshots: unknown modifier '$modifier'; use cmd, shift, alt or ctrl" >&2; exit 1 ;;
        esac
    done
    if [ ! -x "$WORK/key" ]; then
        cat > "$WORK/key.swift" <<'SWIFT'
import CoreGraphics
import Foundation
let code = CGKeyCode(CommandLine.arguments[1])!
let pid = pid_t(CommandLine.arguments[2])!
let modifiers: [(CGKeyCode, CGEventFlags)] = CommandLine.arguments.dropFirst(3).compactMap {
    switch $0 {
    case "cmd": return (55, .maskCommand)
    case "shift": return (56, .maskShift)
    case "alt": return (58, .maskAlternate)
    case "ctrl": return (59, .maskControl)
    default: return nil
    }
}
var flags: CGEventFlags = []
func post(_ key: CGKeyCode, _ down: Bool) {
    let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down)!
    event.flags = flags
    event.postToPid(pid)   // this app only: it needn't be in front, and no other window sees the key
    usleep(25_000)
}
for (key, flag) in modifiers { flags.insert(flag); post(key, true) }
post(code, true)
post(code, false)
for (key, flag) in modifiers.reversed() { flags.remove(flag); post(key, false) }
SWIFT
        swiftc -O "$WORK/key.swift" -o "$WORK/key"
    fi
    local pid; pid="$(app_pid)"
    [ -n "$pid" ] || { echo "screenshots: not running; run 'start' first" >&2; exit 1; }
    "$WORK/key" "$1" "$pid" "${@:2}"
}

# Times resizes of the app's window made from code, the way Hammerspoon, Rectangle or Magnet make
# them (#473). Measure with `start --release`: a Debug build is several times slower.
resize() {
    local pid; pid="$(app_pid)"
    [ -n "$pid" ] || { echo "screenshots: not running; run 'start' first" >&2; exit 1; }
    if [ ! -x "$WORK/resize_timing" ] || [ scripts/screenshot-mode/resize_timing.swift -nt "$WORK/resize_timing" ]; then
        swiftc -O scripts/screenshot-mode/resize_timing.swift -o "$WORK/resize_timing"
    fi
    "$WORK/resize_timing" "$pid" "$@"
}

# Drags songs from Night Drive onto sidebar playlists with the real pointer, several in a row
# without a click in between, and checks what each drop added (#1134). Needs a fresh `start` (the
# sample library as it ships) and moves the pointer: leave the mouse alone while it runs.
drags() {
    local pid; pid="$(app_pid)"
    [ -n "$pid" ] || { echo "screenshots: not running; run 'start' first" >&2; exit 1; }
    if [ ! -x "$WORK/drag_check" ] || [ scripts/screenshot-mode/drag_check.swift -nt "$WORK/drag_check" ]; then
        swiftc -O scripts/screenshot-mode/drag_check.swift -o "$WORK/drag_check"
    fi
    "$WORK/drag_check" "$pid" "http://127.0.0.1:$PORT"
}

# Replays #1311: a run that went behind another app (that is when macOS saves its windows to bring
# back) and then ended with a signal (a crash, a force quit), then a launch that stays in the
# background, as a login item's does. That launch must show its one main window; before #1311 it
# showed none. Each round prints what it saw; a round with no window or two fails the check. Only
# with the Spotify stand-in: it leaves saved windows behind for the app it runs.
restore_check() {
    local rounds="${1:-3}" round pid shown failed=0
    if ! [[ "$rounds" =~ ^[1-9][0-9]?$ ]]; then
        echo "screenshots: restore needs a number of rounds from 1 to 99, got '$rounds'" >&2; exit 1
    fi
    [ -n "$(app_pid)" ] || { echo "screenshots: not running; run 'start' first" >&2; exit 1; }
    if [ "$(defaults read "$APP/Contents/Info" CFBundleIdentifier 2>/dev/null)" = "$REAL_BUNDLE_ID" ]; then
        echo "screenshots: restore runs only without --with-apple-music: it leaves saved windows for the app" >&2
        exit 1
    fi
    for round in $(seq 1 "$rounds"); do
        pid="$(app_pid)"
        if [ -z "$pid" ] || [ -z "$(windows 2>/dev/null)" ]; then
            [ -z "$pid" ] || kill -9 "$pid" 2>/dev/null || true
            restore_launch
            wait_for_window || { echo "screenshots: round $round: the app showed no window in front" >&2; exit 1; }
            pid="$(app_pid)"
        fi
        open -a Finder   # Wax goes behind another app: macOS saves its windows now
        sleep 3
        kill -9 "$pid"
        while kill -0 "$pid" 2>/dev/null; do sleep 0.2; done
        open -a Finder
        restore_launch -g
        if ! wait_for_window; then
            echo "round $round: the launch in the background showed NO window" >&2
            failed=1
            continue
        fi
        sleep 2   # a second window would come right after the first
        shown="$(windows | wc -l | tr -d ' ')"
        if [ "$shown" = 1 ]; then
            echo "round $round: the launch in the background showed its window"
        else
            echo "round $round: the launch in the background showed $shown windows instead of one" >&2
            failed=1
        fi
    done
    [ "$failed" = 0 ] || exit 1
}

# Launches the app as `start` does, but lets macOS bring back the windows it saved. -g keeps it in
# the background.
restore_launch() {
    open -n "$@" --env "SPOTIGLASS_MOCK_BASE=http://127.0.0.1:$PORT" --env "CFFIXED_USER_HOME=$FAKE_HOME" \
        --env "SPOTIGLASS_SCREENSHOT_APPLE_MUSIC=0" "$APP" --args -spotify.clientID screenshot-mode
}

# Switches the macOS appearance while the app runs, the way System Settings does, to check a live
# theme change (the app follows it with Settings > Appearance > System). The first switch remembers
# the appearance from before, and `stop` puts it back.
APPEARANCE_BACKUP="$STATE_DIR/system-appearance.saved"
set_system_appearance() {
    if [ ! -x "$WORK/appearance" ]; then
        mkdir -p "$WORK"
        cat > "$WORK/appearance.swift" <<'SWIFT'
import Foundation
// SkyLight's setter is what System Settings calls; AppleScript's "appearance preferences" does the
// same but needs the Automation permission for System Events.
let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW)
guard let symbol = dlsym(skyLight, "SLSSetAppearanceThemeLegacy") else {
    FileHandle.standardError.write("SkyLight has no SLSSetAppearanceThemeLegacy on this macOS\n".data(using: .utf8)!)
    exit(1)
}
typealias SetTheme = @convention(c) (Bool) -> Void
unsafeBitCast(symbol, to: SetTheme.self)(CommandLine.arguments[1] == "dark")
SWIFT
        swiftc -O "$WORK/appearance.swift" -o "$WORK/appearance" || return 1
    fi
    "$WORK/appearance" "$1"
}
appearance() {
    [ $# -eq 1 ] || usage
    case "$1" in light|dark) ;; *) usage ;; esac
    claim_state
    if [ ! -f "$APPEARANCE_BACKUP" ]; then
        if [ "$(defaults read -g AppleInterfaceStyle 2>/dev/null)" = "Dark" ]; then
            echo dark >"$APPEARANCE_BACKUP"
        else
            echo light >"$APPEARANCE_BACKUP"
        fi
    fi
    set_system_appearance "$1"
}

stop() {
    local pid; pid="$(app_pid || true)"
    if [ -n "$pid" ]; then
        osascript -e "tell application \"System Events\" to tell (first process whose unix id is $pid) to set frontmost to true" \
            -e 'tell application "System Events" to keystroke "q" using command down' >/dev/null 2>&1 || true
        sleep 2
        kill "$pid" 2>/dev/null || true
        # The app saves settings while it quits (a text field ends editing as its window closes).
        # Put the real app's defaults back only once it is gone, or such a write lands after them.
        for _ in $(seq 1 40); do
            kill -0 "$pid" 2>/dev/null || break
            sleep 0.25
        done
        if kill -0 "$pid" 2>/dev/null; then kill -9 "$pid" 2>/dev/null || true; fi
    fi
    local mock; mock="$(mock_pid)"
    [ -z "$mock" ] || kill "$mock" 2>/dev/null || true
    rm -f "$WORK/mock.pid" "$WORK/mock.port"
    defaults delete "$BUNDLE_ID" >/dev/null 2>&1 || true
    defaults delete "$SERVICES_SUITE" >/dev/null 2>&1 || true
    # Each backup goes only once its restore worked, so a failed one can be retried, and one failing
    # never skips the other. Backups another checkout owns wait for that checkout's stop.
    local restore_failed=0 owner saved; owner="$(state_owner)"
    if [ -n "$owner" ] && [ "$owner" != "$ROOT" ]; then
        echo "screenshots: the real app's defaults and the macOS appearance were saved by the run in" \
            "$owner; its 'stop' puts them back" >&2
    else
        if [ -f "$REAL_DEFAULTS_MARKER" ]; then
            saved="$(cat "$REAL_DEFAULTS_MARKER" 2>/dev/null || true)"
            if [ "$saved" = absent ]; then
                # There were none before the run: deleting the run's puts that back. The marker
                # stays until the domain is really gone, so a failed delete can be retried.
                defaults delete "$REAL_BUNDLE_ID" >/dev/null 2>&1 || true
                if real_defaults_absent; then
                    rm -f "$REAL_DEFAULTS_BACKUP" "$REAL_DEFAULTS_MARKER"
                else
                    echo "screenshots: could not delete the defaults this run wrote under $REAL_BUNDLE_ID" \
                        "(there were none before); run 'stop' again, or 'defaults delete $REAL_BUNDLE_ID'" >&2
                    restore_failed=1
                fi
            elif [ ! -s "$REAL_DEFAULTS_BACKUP" ]; then
                # Never delete the real defaults without a backup to put back (a marker left by an
                # older version of this script, or a lost backup file): leave them as they are.
                echo "screenshots: no backup of the real app's defaults in $STATE_DIR; left them as they are" >&2
                rm -f "$REAL_DEFAULTS_BACKUP" "$REAL_DEFAULTS_MARKER"
            else
                defaults delete "$REAL_BUNDLE_ID" >/dev/null 2>&1 || true
                if defaults import "$REAL_BUNDLE_ID" "$REAL_DEFAULTS_BACKUP"; then
                    rm -f "$REAL_DEFAULTS_BACKUP" "$REAL_DEFAULTS_MARKER"
                else
                    echo "screenshots: could not put back the real app's defaults from $REAL_DEFAULTS_BACKUP;" \
                        "run 'stop' again, or import it with 'defaults import $REAL_BUNDLE_ID <file>'" >&2
                    restore_failed=1
                fi
            fi
        fi
        if [ -f "$APPEARANCE_BACKUP" ]; then
            saved="$(cat "$APPEARANCE_BACKUP" 2>/dev/null || true)"
            if { [ "$saved" = light ] || [ "$saved" = dark ]; } && set_system_appearance "$saved"; then
                rm -f "$APPEARANCE_BACKUP"
            else
                echo "screenshots: could not put the macOS appearance back to '$saved' from $APPEARANCE_BACKUP;" \
                    "run 'stop' again, or set it in System Settings and delete that file" >&2
                restore_failed=1
            fi
        fi
        release_state_if_unused
    fi
    rm -rf "$SYSTEM_WORK" "$APP" "$WORK/windows.swift" "$WORK/key.swift" "$WORK/key" \
        "$WORK/appearance.swift" "$WORK/appearance" "$WORK/resize_timing" "$WORK/drag_check"
    [ "$restore_failed" = 0 ] || exit 1
    echo "stopped; screenshots stay in $SHOTS_DIR"
}

case "${1:-}" in
    start) shift; start "$@" ;;
    shot) shift; shot "$@" ;;
    windows) windows ;;
    key) shift; key "$@" ;;
    resize) shift; resize "$@" ;;
    drags) drags ;;
    restore) shift; restore_check "$@" ;;
    appearance) shift; appearance "$@" ;;
    stop) stop ;;
    mock-pid) mock_pid ;;
    *) usage ;;
esac
