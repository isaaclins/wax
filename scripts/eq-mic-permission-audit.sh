#!/usr/bin/env bash
# scripts/eq-mic-permission-audit.sh — guards Wax's promise about recording:
# Wax never asks for the microphone, and the only sound it captures is its own
# (#1223). The equalizer takes Wax's music from a Core Audio process tap on the
# processes macOS holds Wax responsible for; macOS asks once for "System Audio
# Recording Only" (NSAudioCaptureUsageDescription), never for the microphone.
#
# Fails the build on any reference to:
#   - NSMicrophoneUsage              (Info.plist key for mic permission)
#   - AVCaptureDevice                (any input capture)
#   - AVAudioEngine.inputNode        (the input scope of AVAudioEngine)
#   - kAudioObjectPropertyScopeInput / input-scope CoreAudio
# and checks that the process tap stays in the equalizer's own files and that
# Info.plist explains the one question Wax asks.
#
# Greps Spotiglass/ (app sources), SpotiglassTests/ (test target) and
# SpotiglassEQDriver/ (the HAL plugin, #607). Skips the audit script itself and
# `docs/equalizer.md`, which intentionally names the APIs so reviewers know
# exactly what's banned.
#
# ALLOWED_LINES lists reviewed uses by file and exact line content (not line
# number, so moving them doesn't matter and changing them needs a new review).
#
# Wired into `make test` (see Makefile).

set -e

# rg is bundled in modern Xcode CLT and on Homebrew. Fall back to grep if
# someone runs this outside the standard dev env.
SEARCH_DIRS=(Spotiglass SpotiglassTests SpotiglassEQDriver)

if command -v rg >/dev/null; then
  SEARCH() { rg --no-heading --line-number "$1" "${SEARCH_DIRS[@]}"; }
else
  SEARCH() { grep -RIn "$1" "${SEARCH_DIRS[@]}"; }
fi

BANNED_PATTERNS=(
  'NSMicrophoneUsage'
  'AVCaptureDevice'
  'AVAudioEngine.*inputNode'
  '\.inputNode'
  'kAudioObjectPropertyScopeInput'
)

EXCLUDE_FILES=(
  'scripts/eq-mic-permission-audit.sh'
  'docs/equalizer.md'
)

# "<file>|<line content, leading/trailing spaces trimmed>"
ALLOWED_LINES=(
  # The driver answers coreaudiod's stream queries with ZERO input streams, so
  # the device has no input channels. Reading the scope only to refuse it.
  'SpotiglassEQDriver/SpotiglassEQPlugin.cpp|*outDataSize = (address->mScope == kAudioObjectPropertyScopeInput)'
  'SpotiglassEQDriver/SpotiglassEQPlugin.cpp|if (address->mScope == kAudioObjectPropertyScopeInput) {'
  # The equalizer's aggregate device lists the output device's own inputs (a headset
  # microphone) ahead of the tap; these lines count them and switch them off.
  'Spotiglass/Playback/EQTapRenderer.c|kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput, kAudioObjectPropertyElementMain};'
  'Spotiglass/Playback/EQTapRenderer.c|kAudioDevicePropertyIOProcStreamUsage, kAudioObjectPropertyScopeInput, kAudioObjectPropertyElementMain};'
  'SpotiglassTests/EQTapRendererTests.swift|mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeInput,'
)

# Files allowed to make a process tap: the equalizer's (#1223).
TAP_FILES=(
  'Spotiglass/Playback/EqualizerTapRoute.swift'
  'Spotiglass/Playback/LiveEqualizerAudioHardware.swift'
  'SpotiglassTests/AudioEqualizerEngineTests.swift'
  'SpotiglassTests/LiveEqualizerAudioHardwareTests.swift'
)

trim() { local s="$1"; s="${s#"${s%%[![:space:]]*}"}"; s="${s%"${s##*[![:space:]]}"}"; printf '%s' "$s"; }

violations=0
for pattern in "${BANNED_PATTERNS[@]}"; do
  hits=$(SEARCH "$pattern" 2>/dev/null || true)
  if [[ -n "$hits" ]]; then
    # Strip out exempted file paths.
    filtered=""
    while IFS= read -r line; do
      keep=1
      for excl in "${EXCLUDE_FILES[@]}"; do
        if [[ "$line" == *"$excl"* ]]; then
          keep=0
          break
        fi
      done
      if (( keep )); then
        # rg/grep print "file:line:content".
        file=${line%%:*}
        rest=${line#*:}
        content=$(trim "${rest#*:}")
        for allowed in "${ALLOWED_LINES[@]}"; do
          if [[ "$file|$content" == "$allowed" ]]; then
            keep=0
            break
          fi
        done
      fi
      if (( keep )); then
        filtered+="$line"$'\n'
      fi
    done <<< "$hits"
    filtered=${filtered%$'\n'}
    if [[ -n "$filtered" ]]; then
      echo "FAIL: banned mic / audio-recording API '$pattern' found:"
      printf "%s\n" "$filtered" | sed 's/^/    /'
      violations=$((violations + 1))
    fi
  fi
done

for pattern in 'AudioHardwareCreateProcessTap' 'CATapDescription'; do
  while IFS= read -r line; do
    [[ -z "$line" ]] && continue
    file=${line%%:*}
    keep=1
    for allowed in "${TAP_FILES[@]}"; do [[ "$file" == "$allowed" ]] && keep=0; done
    if (( keep )); then
      echo "FAIL: process tap outside the equalizer: $line"
      violations=$((violations + 1))
    fi
  done <<< "$(SEARCH "$pattern" 2>/dev/null || true)"
done

if [[ -f Spotiglass/App/SparkleInfo.plist ]] && ! grep -q "<key>NSAudioCaptureUsageDescription</key>" Spotiglass/App/SparkleInfo.plist; then
  echo "FAIL: Spotiglass/App/SparkleInfo.plist must explain the equalizer's one question (NSAudioCaptureUsageDescription)"
  violations=$((violations + 1))
fi

if (( violations > 0 )); then
  echo
  echo "Wax must never ask for the microphone, and only the equalizer may tap"
  echo "sound, its own only (docs/equalizer.md). If you genuinely need more,"
  echo "discuss the design before adding any of the above APIs."
  exit 1
fi

echo "OK: no microphone APIs, the process tap only in the equalizer, in ${SEARCH_DIRS[*]}"
