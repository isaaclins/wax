# Equalizer

Wax has a realtime 10-band graphic equalizer for the music it plays, from Apple Music's player
and from Spotify's Web Playback SDK. It changes **only Wax's own sound**: other apps sound
exactly as before, nothing is installed, no admin password or Login Items entry is needed, and
the Mac's output device never changes (#1223).

## How users turn it on

1. Open **Settings → Equalizer** and turn on **Enable Equalizer**.
2. The first time, macOS asks once whether Wax may record this computer's audio ("System Audio
   Recording Only"), with Wax's sentence under it: *The equalizer changes only the music Wax
   plays. Wax never records other apps or the microphone.* It asks only when the switch is
   flipped, never at launch.
3. **Allow**: the equalizer is on right away, without flipping the switch again.
   **Don't Allow**: the pane says Wax isn't allowed and offers **Open System Settings**, which
   opens Privacy & Security → Screen & System Audio Recording. macOS applies a change there
   only after Wax quits, so turning Wax on makes it offer **Quit & Reopen**. When Wax opens
   again with the switch still on, the equalizer comes on by itself, without a question. (Wax
   also looks again when it comes to the front and every two seconds while it waits, in case a
   macOS applies the change right away; macOS 27 doesn't.)
4. Pick a built-in preset (Flat, Bass Boost, Vocal, Treble Boost, Acoustic, Electronic,
   Loudness) or drag the 10 sliders (32 Hz to 16 kHz) and the preamp. Changes apply on the next
   audio cycle. User presets save to `~/.config/spotiglass/settings.json`.

Turning it off puts the unfiltered sound straight back. Quitting Wax does the same.

Taking the permission away in System Settings also applies only after Wax quits (macOS offers
**Quit & Reopen**), so the equalizer keeps filtering until then. If a macOS ever takes it away
while Wax runs, Wax stops filtering within two seconds, so its music never goes silent, and the
pane shows the "not allowed" line again.

## How it works

```
  Apple Music: RemotePlayerService ─┐                      ┌──────────────────────────┐
  Spotify: WebKit GPU process ──────┼─ process tap (muted) ─►  Wax's private aggregate │
  (both started for Wax)            │                      │  device: tap in, the     │
                                    │                      │  Mac's output out        │
  every other app ─── plays as before, untouched           │  IO proc: EQTapRenderer  │
                                                           └──────────────────────────┘
```

- **Whose sound.** Neither service plays in Wax's own process. Apple Music plays in macOS's
  `RemotePlayerService` and Spotify in WebKit's GPU process; macOS starts both for Wax and holds
  Wax responsible for them (`responsibility_get_pid_responsible_for_pid`). `WaxAudioProcesses`
  picks exactly those from Core Audio's process list. Wax's own process is left out: the
  equalizer plays from it, and tapping it would feed the filtered sound back into the tap.
- **The tap** (`EqualizerTapRoute`) is a private `CATapDescription` stereo mixdown of those
  processes with `muteBehavior = .muted`, so their unfiltered copy doesn't reach the speakers.
  It follows the processes as they come and go (Apple Music's player starts with the first song)
  by updating the tap's description, without stopping the sound.
- **The output.** A private aggregate device holds the Mac's current output device and the tap
  (with drift compensation). Only the tap's input stream runs: the output device's own inputs,
  such as a headset microphone, are switched off for Wax's IO proc. When the Mac's output
  changes (Control Center, the player's device menu, another app), the aggregate is rebuilt on
  the new device. The system default output itself is never set by the equalizer.
- **The filter** (`EQTapRenderer.c`) runs in the IO proc: it takes the tap's stereo frames,
  applies the cascade in `Spotiglass/Playback/SpotiglassEQDSP.c` (RBJ cookbook biquads,
  transposed direct form II: low shelf, eight peaking bands, high shelf) and writes the first
  two output channels; any other channels stay silent. Nothing on the IO thread allocates, locks
  or makes a system call. Coefficients are computed on the main thread whenever a slider moves
  and handed over through a seqlock, for the device's sample rate.
- **Device work** (creating the tap and the aggregate) runs on one serial queue off the main
  thread, so the switch and the sliders answer at once.

## Privacy

- Wax **never** asks for or uses the microphone (`NSMicrophoneUsageDescription`,
  `AVCaptureDevice`, input nodes and input-scope Core Audio are banned).
- The only sound Wax captures is its own, through the process tap above, after macOS's "System
  Audio Recording Only" question (`NSAudioCaptureUsageDescription` in
  `Spotiglass/App/SparkleInfo.plist`).
- Nothing is recorded or stored: frames are filtered in the IO callback and played.

`scripts/eq-mic-permission-audit.sh` (part of `make test`) enforces this: it fails on any
microphone or input API outside a few reviewed lines, on a process tap outside the equalizer's
own files, and on an Info.plist without the sentence for macOS's question.

## Updating from a release with the driver

Releases before #1223 installed `SpotiglassEQDriver.driver` into `/Library/Audio/Plug-Ins/HAL`
through a root helper registered in Login Items, and switched the Mac's output to "Wax EQ".
After the update, `LegacyEqualizerDriver` removes both once, without asking: it moves the sound
off "Wax EQ" if it is still the output (back to the device used before, else the one the driver
forwarded to, else the built-in output, else any other), has the already approved helper delete
the driver (Core Audio restarts once, so sound drops for a moment), unregisters the helper and
deletes the files the driver used in `/tmp` and Application Support. If the sound can't leave
"Wax EQ", or the helper was never approved, the driver stays and the next launch tries again; it
does nothing while no output uses it.

The helper (`SpotiglassEQPrivilegedHelper`) still ships inside Wax.app only for that removal.
The driver no longer ships. If Wax was deleted while the driver was installed, remove it by hand:
pick your speakers in System Settings → Sound → Output, then

```sh
sudo rm -rf /Library/Audio/Plug-Ins/HAL/SpotiglassEQDriver.driver
sudo killall coreaudiod
```

## Adding a new preset

1. Add it to `EqualizerPreset.builtIns` (`Spotiglass/Settings/EqualizerPresets.swift`).
2. Add a row to `SpotiglassTests/EqualizerPresetsTests.swift` asserting the gains.
3. Run `make test`.

Built-in presets cap band gains at ±9 dB and the preamp at ±6 dB to stay clear of clipping.

## Testing the equalizer

[equalizer-proof.md](equalizer-proof.md) lists what the unit tests prove and what was checked on
a real Mac; [equalizer-qa.md](equalizer-qa.md) is the manual checklist, walked with
`scripts/eq-qa.sh`.

## Known limitations

- **Spotify on a Mac without Premium** can't play real songs, so Spotify's path is checked with
  Wax's own playback web view playing a tone; Spotify's songs play through the same process.
- **AirPods and other headsets:** the output device's microphone stream is switched off for the
  equalizer, so macOS shouldn't move a headset to its call-quality mode. Not yet checked with a
  headset on a real Mac.
- **Sample-rate changes:** the filters are designed for the output's rate when the route starts.
  If something changes the same device's rate while the equalizer runs, the bands sit slightly
  off until the output changes or the switch is turned off and on.
