# Wax EQ — proof bundle

What the unit tests prove about the equalizer (#1223), what was checked on a real Mac, and what
was left out on purpose.

## Automatically verified (XCTest)

Run `make test`. Relevant suites:

| Suite | What it proves |
|---|---|
| `EqualizerCoefficientTests` | RBJ biquad math: zero dB is bit-exact identity, peaking symmetry, shelf gains, Flat gives identity coefficients, every built-in preset gives finite coefficients. |
| `EqualizerABRMSTests` | Through the shipped renderer, 512 frames per IO cycle: Flat is bit-exact to bypass, Bass Boost lifts 32 Hz relative to 8 kHz, no preset clips a −1 dBFS input above ±1.06. |
| `EQTapRendererTests` | The IO callback on Core Audio's layouts: the tap behind the output device's own inputs, interleaved or split stereo, mono tap, mono and multichannel outputs, cycles longer than one filter step, a new curve taking effect on the next cycle, silence without tap data. |
| `AudioEqualizerEngineTests` | The flow: never asking at launch, one question on the first flip, "Allow" starting without a second flip, "Don't Allow" pointing at System Settings and starting by itself once allowed there, stopping when the permission is taken away, following Wax's players and the Mac's output, cleaning up a failed start, and the pane's line for each state. |
| `LiveEqualizerAudioHardwareTests` | The real Core Audio calls short of a tap (which would make macOS ask): process list, the private aggregate device rendering on the current output, failures carrying the step, TCC's answers. |
| `LegacyEqualizerDriverTests` | The one-time removal after an update: the sound leaves "Wax EQ" first (or nothing is deleted), an unapproved helper is never asked, the helper is unregistered, leftovers go. |
| `EqualizerPresetsTests` | Built-in roster, JSON round-trip, clamping, lookup, atomic apply. |

`scripts/eq-mic-permission-audit.sh` fails on microphone or input APIs outside reviewed lines, a
process tap outside the equalizer, or a missing `NSAudioCaptureUsageDescription`.

## Checked on a real Mac (Mac mini M4, macOS 27.0.1, 2026-12-19)

- Apple Music in Wax plays in `RemotePlayerService`, Spotify in WebKit's GPU process; macOS lists
  Wax as responsible for both. A tap on them hears Wax's music; with Wax paused it hears nothing
  while Music.app, another WebKit app and `afplay` keep playing.
- The question macOS shows on the first flip, with Wax's sentence; the pane while asking, after
  "Allow" (live, no second flip) and after "Don't Allow"; the button opening the right page.
- At Flat, Wax plays the tapped sound sample for sample; at −12 dB preamp it plays 0.25× of it.
  The output stayed "Mac mini Speakers", no device was added, another app kept its level.
  Turning the switch off put Apple Music straight back on the speakers.
- Allowing Wax in System Settings after "Don't Allow": macOS applies it only after Wax quits and
  offers "Quit & Reopen"; with "Later" Wax stays "not allowed". Reopened with the switch on, Wax
  comes up live without a question, and its IO callback runs on the tap while Apple Music plays.
  Taking the permission away while live also waits for Wax to quit; filtering continues until then.
- With the old helper still registered (but no driver), launch unregistered it by itself.
- The update with the driver installed, in a notarized build of this change put in place of
  0.8.262 at the same path: with `SpotiglassEQDriver.driver` (0.8.262's own copy) in
  `/Library/Audio/Plug-Ins/HAL` and the Mac's output on "Wax EQ", launch moved the output back to
  the built-in speakers by itself. The old helper wasn't approved on this Mac, so Wax left the
  driver, as it should, and logged `helperNotApproved`.
- The full update with the helper approved, on 2026-12-19 (macOS 27.0.1). Starting point: the
  notarized 0.8.262 from the release page in `/Applications`, its helper approved in Login Items
  (enabled in launchd), 0.8.262's own `SpotiglassEQDriver.driver` in `/Library/Audio/Plug-Ins/HAL`,
  the output on "Wax EQ" and the saved output being the built-in speakers. Sparkle then updated
  the app to 0.8.269 when it quit.
  - First launch of 0.8.269: the output moved back to "Mac mini Speakers" at once. The driver
    stayed, with `helperUnavailable` in the log: the helper process 0.8.262 had started was still
    running from before the update, and an old helper keeps running until the Mac restarts. That
    old helper refuses every caller on macOS 27 ("this helper is not inside an app bundle", the
    path bug fixed in #1222), so it can't delete anything. Nothing else changed; the next launch
    tries again.
  - After that old helper process ended (what a restart does; launchd then starts the helper from
    the updated app on demand), the next launch logged `Removing the old equalizer driver: removed`.
    "Wax EQ" was gone from the outputs, `SpotiglassEQDriver.driver` was gone from
    `/Library/Audio/Plug-Ins/HAL`, the helper was no longer in launchd and its Login Items record
    was disabled, and the saved-output, version and coefficient files were deleted. The sound
    stayed on "Mac mini Speakers".
  - One leftover: `/tmp/com.isaaclins.spotiglass.eq.router.status` is owned by `_coreaudiod`, so
    Wax can't delete it ("permission denied" in the log). It is a 27-byte file in `/tmp`, which
    macOS empties on restart.
  - 0.8.262 itself could not install the driver on macOS 27 for the same reason (its helper
    refuses it), so the driver was copied in place the way the helper installs it (owned by root,
    then Core Audio restarted). An older Wax only left a driver on Macs where its helper worked.

## Checked with a Bluetooth headset (MacBook Pro, macOS 27.0, Wax 0.8.269, 2026-12-19)

- AirPods Max as the output, equalizer on and live, Apple Music playing with a custom curve and
  +10.5 dB preamp: the music stayed at full quality, the Sound menu kept showing the AirPods in
  Stereo, no orange microphone dot appeared and macOS asked nothing about the microphone.
- coreaudiod's log for the same run: when the equalizer started, the AirPods started IO on their
  music profile (`Starting IO on profile tacl`) and no switch to the call profile (`tsco`) was
  requested. Only the tap's input stream runs (`EQTapRenderer_UseOnlyLastInputStream`), so the
  headset's microphone side is never opened.
- To check again: `log show --last 10m --predicate 'process == "coreaudiod" AND eventMessage
  CONTAINS "profile"'` after turning the equalizer on with a headset as the output. `tacl` is
  full quality; a `reqDeviceType: tsco` line means it went to call quality.

## Not checked, on purpose

- A real Spotify song through the equalizer. The Web Playback SDK needs Spotify Premium, and I'm
  not paying for it just for this check (#1239). The tap caught a tone played in Wax's web view,
  and Spotify's songs play in that same process.
