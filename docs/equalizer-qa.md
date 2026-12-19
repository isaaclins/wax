# Wax EQ — manual QA

Run `scripts/eq-qa.sh` to walk the checklist. Each PASS/FAIL/SKIP is appended to
`build/qa/manual-qa-<timestamp>.log` with a UTC timestamp. Use a signed build on a real Mac.

| # | Step | What you confirm |
|---|---|---|
| 1 | question | After `tccutil reset AudioCapture com.isaaclins.spotiglass`, nothing is asked at launch. Turning on Enable Equalizer shows macOS's one question with Wax's sentence. No microphone, admin password or Login Items. |
| 2 | dont-allow | "Don't Allow" leaves one line and "Open System Settings", which opens Screen & System Audio Recording with Wax listed. |
| 3 | allowed-in-settings | Turning Wax on there makes macOS offer "Quit & Reopen". After it, Wax opens with "Live" under the switch, without a question and without touching the switch. |
| 4 | only-wax | With Wax and another app playing, a preset changes only Wax's music. Sound → Output still shows your device; no "Wax EQ". |
| 5 | preset:Flat … preset:Loudness | Each built-in changes the tonality the expected way. |
| 6 | save-preset | "Save preset…" named "MyTest" lands under Saved and in `~/.config/spotiglass/settings.json`. |
| 7 | reload-preset | After relaunch, "MyTest" is still there. |
| 8 | delete-preset | Delete removes "MyTest" from the picker and the file. |
| 9 | disable | Turning it off keeps the song playing, unfiltered, on the same output. |
| 10 | update-from-driver | On a Mac where an older Wax installed the driver, the update removes "Wax EQ", the driver and the Login Items entry once, without a question, and the sound stays on the device it used before. |
