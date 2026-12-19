# Wax EQ — proof bundle

What the unit tests prove about the equalizer (#1223), what was checked on a real Mac, and what
still needs one.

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

## Still needs a real Mac

- A headset (AirPods) as the output, to confirm macOS keeps it out of call-quality mode.
- The helper deleting the driver on that update. It needs the old helper approved, and macOS's
  "allow background activity for all users" admin prompt drops typed characters from automation,
  so it couldn't be approved on this Mac. The deletion itself is the helper's `removeDriver` call,
  which is unchanged; what this change adds around it is covered by `LegacyEqualizerDriverTests`.
