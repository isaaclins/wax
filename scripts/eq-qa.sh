#!/usr/bin/env bash
# scripts/eq-qa.sh — interactive manual-QA walkthrough for the Wax EQ.
#
# Usage: scripts/eq-qa.sh
#
# Walks the tester through the equalizer checklist (#1223):
#   the one question → Don't Allow → allowed in System Settings → only Wax's sound →
#   toggle each preset → save+reload "MyTest" → delete → disable → update from the driver
#
# At each step the script prints a "do X, then press y or n" prompt and
# appends the result + timestamp + a screenshot-prompt to build/qa/manual-qa.log.

set -eu

LOG_DIR="build/qa"
LOG_FILE="$LOG_DIR/manual-qa-$(date +%Y%m%d-%H%M%S).log"

mkdir -p "$LOG_DIR"

log() {
  printf '%s\t%s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$*" | tee -a "$LOG_FILE"
}

prompt() {
  local step="$1"
  local instruction="$2"
  local screenshot="${3:-}"
  echo
  echo "=== $step ==="
  echo "$instruction"
  if [[ -n "$screenshot" ]]; then
    echo "Screenshot suggestion: $screenshot"
  fi
  local answer
  read -r -p "PASS? (y/n/skip): " answer
  case "$answer" in
    y|Y) log "PASS  $step";;
    n|N) log "FAIL  $step"; failures=$((failures + 1));;
    *)   log "SKIP  $step";;
  esac
}

failures=0

log "BEGIN  Wax EQ manual QA"

# 1. the one question
prompt "question" \
  "Run: tccutil reset AudioCapture com.isaaclins.spotiglass, then launch Wax. \
Nothing is asked at launch. Open Settings → Equalizer and turn on 'Enable Equalizer'. \
macOS asks once whether Wax may record this computer's audio, with Wax's sentence \
under it. Nothing asks for the microphone, an admin password or Login Items." \
  "The macOS question over Settings → Equalizer"

# 2. Don't Allow
prompt "dont-allow" \
  "Answer 'Don't Allow'. The pane says Wax isn't allowed and offers 'Open System \
Settings'. The button opens Privacy & Security → Screen & System Audio Recording, \
with Wax under 'System Audio Recording Only'." \
  "The pane after Don't Allow"

# 3. allowed later
prompt "allowed-in-settings" \
  "Turn Wax on in that list. macOS offers 'Quit & Reopen': choose it. Wax opens \
again with 'Live' under the switch, without a question and without touching it." \
  ""

# 4. only Wax's sound, output unchanged
prompt "only-wax" \
  "Play a song in Wax and something in another app (Music, a video in a browser). \
Pick 'Bass Boost': only Wax's music changes. System Settings → Sound → Output \
still shows the device you had; no 'Wax EQ' is listed and no other app's sound \
dropped." \
  ""

# 5. preset toggle (each of the 7 built-ins)
for preset in "Flat" "Bass Boost" "Vocal" "Treble Boost" "Acoustic" "Electronic" "Loudness"; do
  prompt "preset:$preset" \
    "In Settings → Equalizer, pick '$preset' from the preset picker. \
The 10 sliders should snap to the preset's curve. Play a familiar track and \
listen: $preset should change the tonality in the expected direction (e.g. \
Bass Boost lifts lows, Treble Boost lifts highs, etc.)." \
    ""
done

# 6. save user preset
prompt "save-preset" \
  "Drag some sliders to a non-built-in curve. Click 'Save preset…', name it \
'MyTest', click Save. The picker should now show 'MyTest' under Saved." \
  "Picker dropdown showing 'MyTest' under Saved"

# 7. reload MyTest
prompt "reload-preset" \
  "Quit Spotiglass. Relaunch. Open Settings → Equalizer. \
Confirm 'MyTest' is still in the picker under Saved (proves the save persisted \
to ~/.config/spotiglass/settings.json)." \
  "Picker dropdown after relaunch still showing 'MyTest'"

# 8. delete MyTest
prompt "delete-preset" \
  "Pick 'MyTest' in the picker; click Delete. The preset should disappear \
from the picker and from settings.json." \
  ""

# 9. disable
prompt "disable" \
  "Turn 'Enable Equalizer' off while a song plays. The song keeps playing, now \
without the curve, on the same output." \
  ""

# 10. update from the driver
prompt "update-from-driver" \
  "On a Mac where an older Wax installed the driver (Wax EQ in Sound → Output, \
Wax in Login Items), update to this build and launch it. Without any question, \
'Wax EQ' disappears from Sound → Output, the sound plays on the device it played \
on before, Wax leaves Login Items, and /Library/Audio/Plug-Ins/HAL has no \
SpotiglassEQDriver.driver. Sound drops once for a moment while macOS reloads." \
  ""

echo
if (( failures > 0 )); then
  echo "QA finished with $failures failure(s). Log: $LOG_FILE"
  exit 1
fi
echo "QA finished. All checked steps PASS. Log: $LOG_FILE"
log "END    Wax EQ manual QA — 0 failures"
