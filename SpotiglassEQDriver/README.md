# SpotiglassEQDriver

> Since #1223 Wax no longer ships or installs this driver. The equalizer filters
> Wax's own sound through a Core Audio process tap ([docs/equalizer.md](../docs/equalizer.md)),
> and the app shares only `SpotiglassEQDSP.{h,c}` with this directory.
> Releases that installed the driver have it removed once by the app after the update.

CoreAudio AudioServerPlugIn that registers "Wax EQ" as a virtual
output device and applies a 10-band biquad cascade in its IO callback.

## What's in this directory

| File | Role |
|---|---|
| `EQCoefficientFrame.h` | Binary layout of the shared-memory channel. Mirrors `Spotiglass/Playback/EQCoefficients.swift`. |
| `EQCoefficientReader.{h,c}` | Real-time-safe seqlock reader. Read from inside `DoIOOperation`. |
| `SpotiglassEQDSP.{h,c}` | Transposed direct-form-II biquad cascade. Hand-written so it auto-vectorises and stays free of allocations / locks. |
| `SpotiglassEQPlugin.cpp` | `AudioServerPlugInDriverInterface` vtable + factory function. Property handlers are scaffolded (`TODO(PROP)`) so the file maps to the structure each one must follow. |
| `Info.plist` | Standard `AudioServerPlugIn` plist with the factory UUID and the `kAudioServerPlugInTypeUUID` binding. |

## Building the `.driver` bundle

`./build-driver.sh` (or `make build-driver`) produces a standalone driver bundle at
`../build/SpotiglassEQDriver.driver`, and `./run-driver-tests.sh` runs its tests. Nothing embeds,
signs or installs it any more.

## Status of property handlers

`SpotiglassEQPlugin.cpp` has `TODO(PROP)` markers on the property-routing
dispatchers. The DSP path (`DoIOOperation` → `SpotiglassEQDSP_Apply`) is
complete and is exercised independently by the Swift tests via the same
biquad math implementation. Apple's `NullAudio` sample (and the open-source
BlackHole / BackgroundMusic plugins) demonstrate the exact selector
dispatch table each of those `TODO` functions has to fill in.
