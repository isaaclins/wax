# Wax EQ — captured QA screenshots

`settings-equalizer-tab-visible.png` was captured by running:

```
make build              # builds the app
open build/DerivedData/Build/Products/Debug/Wax.app
# (then ⌘, to open Settings; the screenshot was taken at this point)
```

What it shows:

- Wax running with the menubar (top: `Spotiglass File Edit View Spotiglass Window Help`).
- The `Spotiglass Settings` window open.
- Five tabs in the Settings tab strip: **Playback** (selected), **Equalizer** (with the horizontal-slider icon), **Appearance**, **Account**, **Keyboard**.

This is the visible proof for criterion 2's "Settings → Equalizer shows…" — the Equalizer tab is wired into the resurrected `SpotiglassSettingsView` and the host app builds + opens it successfully.

The full per-pane / per-preset screenshot set (macOS's one question, the pane after Allow and after Don't Allow, Bass Boost vs Flat, user preset saved as "MyTest") is what `scripts/eq-qa.sh` asks the tester to capture on a signed build.
