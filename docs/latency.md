# Latency

Every interaction in Wax shows its result within **50 ms** (#656): every click, key, scroll,
menu, playback control, search keystroke and page change. When the real result needs the network
or Apple Music, the app shows at once that it heard the input (the button changes, the page opens
with a loading state), and that first reaction is what counts.

A PR that touches an interaction runs `scripts/latency-test.sh` on a Mac and puts the times before
and after in its description.

## How it's measured

```sh
scripts/latency-test.sh                                # every interaction, Release build
scripts/latency-test.sh --only palette.open,list.scroll # just these
scripts/latency-test.sh --look '{"colors":[{"hue":0.05,"reach":0.8}],"grain":0.45}' # with a look of my own saved
```

Only one timing run goes at a time on a Mac: each brings its window to the front to measure real key
presses, so two would take the keyboard from each other. A second one stops at once and says so (with
`--ci` it waits). Checkouts taking screenshots next to it are fine.

The script builds the Release app and starts it in [screenshot mode](screenshots.md) on the sample
library, with a 1000-song playlist added for scrolling. No account and no sound are involved. The
window is 1320 by 860 points; when the script can't place it (System Events refused, as over ssh),
the probe makes it that size, since a smaller window lays the app out differently (the volume turns
into a button, and only a few songs are in reach of a click). It looks again before every try, as the
window can go back to a smaller size after the launch (#1450). The app then runs its own probe
([`InteractionLatencyProbe`](../Spotiglass/Infrastructure/InteractionLatencyProbe.swift)): it
presses each shortcut and clicks each control 8 times. Keys and clicks are real events posted to
its own event queue, so they go through the same key monitors, menu shortcuts and hit testing as a
press on the keyboard; the window server step before that is left out, about 1 ms (see
[Waiting for the display](#waiting-for-the-display)). Keys are made the way the
keyboard makes them, from a Core Graphics event on the key that types each character on the Mac's
layout: SwiftUI's menu bar ignores a key made with `NSEvent.keyEvent` or with its characters set by
hand (#677), and macOS moves a shortcut the layout can't type to another key (⌘[ is ⌘ö on a Swiss
German keyboard), so Back is pressed with the key its menu item shows. A scroll goes straight to
the list's scroll view, where a real one ends up. The clock starts when the first event goes out.

Clicks are found by place in the window's views, since SwiftUI's own controls aren't in the app's
accessibility tree unless an assistive app asks for it: play/pause by its label in the player bar
only (a Home card's Play button never takes the click), the scrubber by its track, the artist under
the song as the bar's one scrolling line, the volume slider at the bar's right end, Play in a
playlist's header beside the cover, just above the list. A right-click goes straight to the list
under the pointer (every page, the sidebar and Home are lists), which asks the clicked row or card
for its menu and opens it: posted to the window, SwiftUI's rows open their menu only for the real
mouse button. A menu runs its own loop while it's open, in which the probe doesn't run, so a menu's
try ends when it starts showing and the menu closes itself right away. Play Now in the queue is the
item of a queue song's menu, chosen from that menu.

A try ends at the first frame Core Animation commits after the state the screen draws from has
changed (the player says paused, the palette is open, the list has moved). One display refresh
(16.7 ms at 60 Hz) is added for that frame to reach the screen. A main thread that is busy after
the input delays that frame, so it counts in full. This rests on SwiftUI updating the views from
that state before the same commit, which is how it draws; the probe doesn't read pixels back.

The script waits as long as the steps keep coming: the app writes the step it starts to a
`.progress` file next to its report, and a step that runs over 5 minutes stops the run with its name
(`scripts/latency-wait.sh`). Steps that keep starting aren't enough: the app also writes how many
tries got through (their result showed) and what last kept one from it, and 5 minutes with no try
through stop the run too, with the step it is on and that problem. Steps whose tries all failed,
each just under 5 minutes, once ran on silently until the whole test run was killed (#1305). The
limits are wall-clock time, and a run stopped from outside says the step it was on. An app that
quits without a report ends the run at once, also when it quit before the script found its process
(#1251).

While it launches the app writes what it still waits for (the window, the library, the player),
and a launch that never got ready says which in the report. Each of the three that gets ready for
the first time starts the probe's 90 s over, instead of 90 s for all of them: on a busy Mac a
launch that kept moving still ran out (#1229). One that went again (the window closed) starts
nothing over when it comes back. An app that shows no window within 2 minutes stops the run with
where its main thread is stuck. The app starts without the windows an
earlier run left for macOS to restore. A launch behind another app restored those and showed no
window at all (#1273). Should a launch still come up without one, `scripts/screenshots.sh start`
sends the reopen a Dock click sends and says it wasn't expected. Launched
behind another app, the probe takes the keyboard while it waits, the way it takes it back between
tries (below): macOS turns the app's own activate() down then. The report and that file are written
in `$TMPDIR` and the report copied to `build/latency/` after: from a checkout on an external drive,
macOS would hold the app's writes there until someone allowed access to a removable volume (#1230).
There's no limit for the whole run, so more steps never turn a slow run into "no report".

The run's sample-library mock takes a free port of its own unless `SPOTIGLASS_MOCK_PORT` gives
one, so screenshot mode open in another checkout doesn't stop it (#1274). With screenshot
mode open in this checkout, the run refuses to start: its cleanup would stop that session.

`menu.firstShortcut` runs before every other step and has one try: the first menu bar shortcut
after launch, which no later try can be again. It took 69-110 ms while later ones took 8-40 ms,
and dropping each step's slowest try hid it (#862). The step presses Seek Forward (⌘→): no keymap
entry and no `MenuOnlyShortcuts` item takes that key, so the menu bar finds the item with its own
key lookup, where #862 was slow, and the player bar shows the jump without waiting for the player.
Until #962 it pressed ⌥⌘S, which the key monitor runs itself, so a slow first lookup wouldn't have
shown. Right after the menu bar changes, the first shortcut looked up in it brings SwiftUI's menu
items up to date, 50 ms the first time after launch.
From launch until the first key or click (at most a minute), the app now looks up one nobody uses
(⌃⌥⇧⌘F19) whenever the menu bar has been quiet for 0.3 s, so that work is done before anyone
presses a key ([`MenuBarWarmUp`](../Spotiglass/App/SpotiglassApp.swift)).

The same happens later on: selecting a song turns Pin and Add to Queue on in the menu bar, and
⌥⌘P pressed right after the click took 53-75 ms in some tries, since it brought the menu bar up to
date itself (#997). `menu.pinAfterClick` and `menu.enqueueAfterClick` click a song in the long
playlist, untimed, and press ⌥⌘P or ⌥⌘E the usual 0.35 s later. After launch the warm-up now looks
up again 60 ms after each change to the menu bar, once no key, click, drag or scroll has come in
that time either, so it waits until a stream of input stops. One such lookup takes 8-15 ms; the key
after it doesn't pay for it. In a full probe run there were 359 (median 9 ms, 1 in 100 over 19 ms),
about one per interaction that changes the menu bar, and none in a stretch where the app played
with nothing touched. Add to Queue shows nothing until the player has the song,
which is the player's time and not the key's, so its try ends when the command runs.

Every run also times the launch: from the moment the process started (the kernel's start time, so
everything before `main` counts) to the first frame with the main window ordered in, and to the first
frame with the library's playlists in it, one display refresh added as for every time. A window
behind another app counts from then too, not from when it's brought forward (#1276): behind a
window that covered it for 5 s, Wax ordered its window in after 322 and 354 ms, against 360 and 367
in front, and macOS called it visible only after 5.3 and 5.4 s. The report
has it as `launch` and the script prints it as its second line; it's reported, not held to a
budget. The probe starts when the window's root view appears, before that window's first frame.

The time checked against 50 ms drops the single slowest try, since a busy machine now and then
stalls for a frame; a try that never showed within 3 s counts as the slowest. The report lands in
`build/latency/report.json`, with what the app showed for every try that went wrong. Run it on a
quiet Mac: with builds or tests running next to it, times rise.

Why they rise (#1271, seen in one Time Profiler run): between tries the main thread sleeps 0.35 s,
as it does between two clicks. When the input came and the Mac's four performance cores were busy
with other work, macOS often woke it on an efficiency core and moved it to a performance core only
17-20 ms later. In that run, at a load average of 6-22, 13 of 16 timed tries of ⌥⌘P after a click
and the pop-out's Play/Pause spent their first 17-20 ms on an efficiency core. The one ⌥⌘P try that
ran on a performance core the whole way needed 12 ms of work (28.9 ms with the frame), the others
20-28 ms. An interaction that needs 20-30 ms of work before its first frame has no room left then,
which is why its checked time goes over 50 ms in some runs and not in others; less work is what
fixes it.

What #1289 cut, from Time Profiler runs of the five (Release, 8 tries each). Edit Look… built its
whole panel on every opening, about 30 ms of work on an efficiency core; the panel is now built the
first time and then only fades and shrinks in and out, its controls switched on right after the
opening frame and off once it has faded out (turning them on or off runs every control again, which
put the closing at 20 ms of work when it happened in the closing frame). Checked 24-25 ms on a quiet
Mac, 33 at a load of 25. The pop-out's Play/Pause ran the whole pop-out again, its glass, header and
lyrics, on every change of the player; they now follow only what plays (`LyricsPopOutShell`).

The other four did work in the first frame that nobody could see in it, and it now follows right
after (`MainRunLoop.afterThisFrame`):

- **The pop-out's Play/Pause.** The click told the player first, so the frame that turned the button
  also drew the main window's player bar, the rows' marks and the closed lyrics stepping out of the
  window (#704). Its own frame now turns only the button, and the player hears of the click right after
  it, a few ms later. The probe ends the try when the button itself has turned, not the player.
- **⌥⌘L.** SwiftUI's opacity took a pass over the lyrics' and the page's views to start the fade. The
  lyrics now fade as one layer over the page, which stays as it is under them. Everything else follows
  two display refreshes apart: the lines' look around the current line, the scroll to it, the loading,
  the keyboard. The lines jump to the current one instead of gliding there through the whole fade, and
  closing lyrics keep their look until they have faded out. While a song plays the lines now run
  again only when the current line changes, not 60 times a second with the whole lyrics page (about
  6 ms a refresh).
- **⌥⌘P after a click.** The song's own row shows the pin. The sidebar's list, which measures and sets
  up every row on screen again for a new one, follows a frame later, and the menu bar's Unpin after
  that.
- **A letter in the palette.** Only the field follows its text; the list, the filters and the key hints
  come right after. That is 5.9 ms of work instead of 10.4. What is left is mostly macOS handling the
  key (about 7 ms, part of it waiting for the window server to hide the pointer) and the wait for the
  display's next tick, which a real key has too (#1359, below).
- **A letter in the palette over a long playlist.** The songs' names are prepared once, away from the
  main thread as the palette opens, and each letter searches that text (`PaletteSearchText`) and builds
  only the rows it shows. It prepared, scored and built every song again for each letter before.

`--only` still runs `menu.firstShortcut` first, as a full run does, and leaves it out of the report
unless it is one of the ids or didn't get through (no key window, or it never showed). Without it,
the first menu shortcut's one-time cost landed on the first try of whatever came first: the menu
bar's first action loads a framework for its donations (12-20 ms, most of it waiting for the disk),
which made `--only menu.pinAfterClick`'s first try 54 ms.

Another app on the same desktop (a test run's window) can take the keyboard in the middle of a run.
Before each try the app takes its window back: it asks the app in front to pass activation on
(`activate(from:)`), and if that doesn't take, has LaunchServices open it. In front of a system
alert (a "would like to access" prompt), macOS turns down everything but LaunchServices (#1240).
A try it had no key window for, before or when it timed out, is done again, since its input went
to the other app. When that happens as often as there are tries (at least three times), the check
fails as `SETUP` ("the app had no key window"), never as `SLOW` (#1195).

Three things of another app take clicks or keys while Wax stays active with its key window: an open
menu and Spotlight (both only the scrubber's clicks), and the mouse button held for a drag (every
step). Before each input the app waits until they are gone, at most 30 s; then it goes on. A step that
doesn't lose its input to a menu (`losesClicksToMenus`) doesn't look for one, so its own misses count.
A try that one of them took is done again, and the report counts it. When that happens as often as
there are tries (at least three times), the step fails as `SETUP` and names the app. A sheet or a
permission prompt of another app doesn't take clicks this way. Neither does the pointer leaving the
scrubber before or during a click there (#1455; `ScrubberViewTests` covers the events, not the hover).

A try whose window became smaller than 1320 by 860 points on the way is done again too, whether it
showed or not. When the window won't take that size, five tries at setting it half a second apart, the
run ends as `setup failed` right after the launch, or the step fails as `SETUP` later on; both name the
size it had (#1450). macOS never makes a window taller than its screen, so on a screen lower than 860
points, like the one GitHub's runner has, the window is as tall as the screen allows.

Interactions that are over 50 ms on a Mac today (a `.frames` one: over one display refresh), or so
close that a busy Mac takes them over (#1271), are listed under `known` in
[`scripts/latency-baseline.json`](../scripts/latency-baseline.json), with the issue that fixes
each one and its time when it was listed. They're reported but don't fail the run, unless one gets
more than twice as slow as that time or stops showing. One listed while still within 50 ms can have
a ceiling of its own instead (`failsAboveMs`; no entry has one now): twice its time would let a real
slowdown through, and a quick run under 40 ms doesn't call it fixed: it was within 50 when listed.
Anything else over 50 ms fails it. When a fix lands, its entry goes.

### Waiting for the display

While something in the app animates, macOS hands a key to it only with the display's next refresh, so
it waits up to 16.7 ms before Wax hears of it. A key from outside the app waits as long as one the
probe posts to itself, so the probe keeps posting its own and the wait stays in its times (#1359).

Measured in a small app of its own on 2026-12-23 (Mac mini M4, 60 Hz, load 10-14), 20 keys each way,
from sending the key to the app's `sendEvent`. "Animating" is a SwiftUI view 0.1 s into a 0.24 s
animation like the palette's. Median and range in ms:

| How the key is sent | Nothing moves | Animating |
|---|---|---|
| `NSApp.postEvent`, as the probe does | 0.2 (0.1-2.0) | 7.2 (1.4-16.2) |
| `CGEvent.postToPid`, through the window server | 0.5 (0.3-10.2) | 10.1 (1.7-15.8) |
| `CGEvent.post` into the login session | 1.5 (1.0-5.8) | 12.9 (2.6-21.2) |
| `CGEvent.post` where the keyboard's events come in (`.cghidEventTap`) | 1.2 (0.9-5.0) | 7.5 (1.2-16.5) |

No key was pressed by hand: the last row enters the window server where the keyboard's events do, and
what comes before that isn't measured.

In Wax, `palette.type` empties the field 0.35 s before its letter, and the palette is still settling
then: the letter waited 8.7 ms (0.2-15.3) posted by the probe and 9.9 ms (2.4-10.7) sent from another
process, about 20 each. The first frame was there 21 ms after the key both ways. With a second more
to settle, a letter from the other process waited 0.5 ms (0.4-4.9, 7 tries). Someone typing on while
the results change is in the first case, so the target for typing counts the wait: the 50 ms hold up
to one refresh of waiting and one for the frame to reach the screen, which leaves about 16 ms for
macOS and Wax to handle the letter. They take about 12. The 40 ms #1289 aimed for left 7.

## Long lists

The `list.*` interactions are the ones `LongListScrollCostTests` makes in a 2,000-song playlist
(#655, #683), here in the probe's 1000-song one, so CI holds them too (#749): `make test-speed`
checks the same things against 50 ms, but nothing runs it on its own. The probe clicks only songs a
click reaches (the page's pinned header and the player bar cover some of the list's rows), and the
first click hands the keyboard to the sidebar before each try, as a freshly opened playlist has
it. A shift-click selects 30 songs: the first song on screen is clicked, the list scrolled until
the 30th is in its middle, and that one shift-clicked. ↓, shift-↓ and the click after a range come
after a song clicked and a shift-click up to the second song on screen (up to 8 songs), as the
test's arrow keys do (#718); the click lands below the range. The test's right-click is
`menu.song` (#680), its playback `playback.toggle.longList`.

`list.scroll` and `list.flick` time one wheel event each: from the event to the first frame that
shows the list moved. The test holds every frame of a whole flick to 50 ms; the probe holds the
first one.

`list.sort` makes the pick the playlist's sort menu makes (#1052), each try another column or the
playlist's own order: a menu runs its own loop, in which the probe doesn't run. It ends at the
first frame that lists the songs in the new order. A new sort is shown in a new list, with the
first 100 songs in that frame and the rest right after it. Each column's sort keys are worked out
once while the songs stay the same, from the bytes of plain ASCII text, and the sort moves places,
not rows: the sort took about 10 ms of the pick before and 1-4 ms after. 47-51 ms (checked 52-54)
on an idle Mac on 2026-12-10, still listed with #1077: most of the rest is the new list laying out
its first screen.

`list.removeSong` and `list.moveSong` change the page's songs (#1127). Whatever changes them,
SwiftUI's list then goes through all of its rows in that frame: it diffs them and runs each row's
view, 25-35 ms for 1000 songs, so Delete showed after 60-85 ms and a drop after about 73. Three
things bring them down:

- A row is built again only when its own song changed. Each row's key held a counter of the whole
  list, so taking one song out built every row again.
- The list shows the change before the page makes it. For Delete it hides the song's row and moves
  the rows under it up, in the key's frame, without touching the table's rows: hiding a row in the
  table built the rows that come up from below in that frame, about 8 ms each. The space they fill
  at the bottom stays empty for that one frame. For a drop the table moves the rows itself
  (`moveRow`), only when every row it moves is on screen: a row it had to build would come from the
  order the page still has.
- The page's change follows in the next frame, in the pass that puts the rows back, so both land
  in one frame (`MainRunLoop.afterThisFrame`). The list does this only when the page says it changes
  the songs at once (`TrackListRowsEdit.showsAtOnce`): Liked Songs asks first, and a refused removal
  or drop shows a message, so their rows would come back a frame later.

`TrackListRowsEditTests` records what each frame showed and fails if one shows the song again
between the two steps. Before and after, Release build on a Mac mini M4 with other agents running,
2026-12-11: Delete 82.7 ms median (83.5 checked) → 24.1-24.9 (26.8-30.0) in three runs; the drop
72.5 (73.8) → 18.8-20.0 (21.1-22.0).

Measured on 2026-12-02, Release build of 0.8.118, Mac mini M4 with other builds running, two runs
(a range where they differ). Median and checked time in ms:

| Interaction | Median | Checked |
|---|---|---|
| `list.scroll` | 31 | 34 |
| `list.flick` | 40 | 41 |
| `list.firstClick` | 44-47 | 44-54 |
| `list.click` | 40 | 41 |
| `list.shiftClick` | 53-54 | 55-57 |
| `list.shiftDown` | 44-46 | 46-58 |
| `list.down` | 52-56 | 61-67 |
| `list.clickAfterRange` | 59-63 | 69-71 |
| `list.selectAll` | 77-84 | 78-93 |
| `menu.song` | 18 | 21 |

On CI's runner, as `LongListScrollCostTests` found (#748), a plain click posted to the app's event
queue reaches the window and the list's own handling of clicks, but the table never selects its
row. The probe tries one before the first click step; where it doesn't select, each click is still
posted, and handed out at once, and for a plain click the table then selects the row itself, as
the test does; the report says so next to those steps' names. Shift-click and ⌘A (#710) and the
arrow keys after a shift-click (#718) are the list's own there too, so a slowdown in them fails CI
(#840). What CI can't hold is the table's own selection on a plain click. Their `ci` times: the
first click, a click and the flick are the slower median of two runs (51, 50 and 62 ms). The rest
showed in one run so far and have half again on top: the click after a range 40 ms (60) and the
right-click 24 (36) on 2026-12-02, and on 2026-12-03, once they went through the list's own
handling, the 30-song shift-click 46 ms (69), shift-↓ 50 (74), ↓ 51 (77) and ⌘A 65 (98). Before
that the table made the range there, at 163, 97, 106 and 140 ms.

#694 has ⌘A at 7.7 s and a shift-click over 30 songs at 98 ms in the test's 2,000-song playlist.
In the probe's playlist they were at 42-43 ms checked, and with the Mac overloaded (load over 100) at
63 and 57. #1405 took SwiftUI's walk through all the rows, which any change of the page's selection
costs, out of the frame that shows it: the list draws the rows on screen selected itself and hands the
page the selection right after that frame (`TrackListSelectionShortcuts.Coordinator.select`). In three
runs on 2026-12-25 (Release, Mac mini M4, load 6-7) ⌘A took 37-38 ms median and 38-39 checked, the
shift-click 34-35 and 34-43, so both are off the list. In three more with the load between 4 and 11,
⌘A took 38-39 median and 40, 45 and 50 checked, the shift-click 35 and 36-37. Since then both steps
end when the rows on screen are drawn selected, not when the page has the selection.

What is left of ⌘A is every row on screen turning selected; a shift-click changes about half of them.
#1417 made that a tenth less work: 80 million instructions instead of 89 up to the frame, the app
counting its own in the probe, 10-13 tries each. A row's accent rail and tint are one view instead of
two, and follow the blue the table gives the row instead of a second message from the list. The
clock hardly shows it. Time Profiler runs have the main thread on an efficiency core for the first
17-20 ms of most tries (see [How it's measured](#how-its-measured)), so a tenth of the work is about
1 ms, less than two runs differ by. In four runs at a load of 4-12 ⌘A took 37-42 ms median and 39,
42, 42 and 47 checked; main without the change took 39-43 and 40 and 43 in two runs at 8 and 14. Simpler
stacks, fixed column widths and plain texts in the row changed the rest by 3% at most.

Much of that rest was SwiftUI drawing each row's texts again, since `.primary` and `.secondary` are
other colours on the blue. The rows' texts now keep the letters they have and only change the colour
multiplied over them (`trackRowTextColor`); a text with emoji, which have colours of their own, is
still drawn again. In a Debug test with 8 songs on screen the frame of ⌘A went from 57 to 41 million
instructions, and 60 texts alone from 36 to 8. In a small app with rows like these, building a row
costs 5% more for it.

The menu bar's Pin and Add to Queue items now follow a selection after the frame that shows it.
Edit > Select All sends the table `selectAll:` instead of a key and still built every row, 5.6 s for
2,000 songs; the list now takes it over too (`TrackListSelectAllCommand`), 22-24 ms in the long-list
test.

Going from a range back to one song, with ↓ or a
click, took 52-71 ms and shift-↓ up to 58 ms: each row the selection left or reached was built
again, and its track number, a string literal, was looked up as a key in the app's language, which
makes macOS parse the whole strings file again each time. The localization audit now refuses such
literals (scripts/audit-localization.sh). Since #843 the three are at 33-46 ms median, but their
checked times still reached 46-50 ms in six runs on a busy Mac, so they stay listed with #837 at
those times until they're under 40 in every run. The probe's range is at most 8 songs.
Over a range of 30, measured with a temporary probe change on 2026-12-02 (six runs, load around
30), shift-↓ mostly stays at 33-36 ms, but ↓ (40-50 ms median, up to 55 checked) and the click after
it (34-46 ms median, up to 54 checked) reach 50: each row on screen whose selection changes costs
about 1 ms, and there are more of them. That is left with #837. The first click
was at 61 ms checked in an earlier run the same night, so it stays listed with #689 until a quiet
Mac gets it under 40.

## In CI

CI runs `scripts/latency-test.sh --ci` on every push to `main` and right away on pull requests from forks (job "Interaction latency (Release)", see [ci-and-releases.md](ci-and-releases.md)). For a pull request from this repo it runs on my own Mac before merge, with the rest of the full tests. The one push to `main` it skips is a release commit that changes only version numbers, release notes, the changelog and the appcast, and only when the run on the merge it ships passed this job (#1264).
GitHub's macOS runners are slower than a Mac and swing more. On the macOS 26 runner play/pause took about
80 ms and ⌘K 200-290 ms. On the macOS 27 one CI uses since #1480 they took 40 and 34 ms in the first run, but a
new color 122 ms and a jump to an artist 100 ms, so the 50 ms line can't be checked there either. Instead every interaction has its time
on that runner under `ci` in the baseline file, and the job fails when all its odd or all its even
tries take more than twice that, when more than one try never shows, or when it is new and has no
time there yet. That catches a change like #645 (play/pause going from 50 to 610 ms with a long
playlist open): slower code slows every try, or every other one where the tries open and close
something in turn. The runner itself is sometimes busy for a few seconds, which slows only the tries
it falls on, so the median isn't what counts there: on 2026-12-26 the first click in a long playlist
took 94, 110, 169, 173, 142, 120, 85 and 63 ms with nothing wrong. Slow tries in no such pattern are
left to the run on a Mac, which checks the second slowest try. A `ci` time of `null` means
the step has no time there yet and isn't held to one: the job reports it and asks for its median
once it shows. Whether something is within 50 ms is what the run on a Mac says, and a PR
that touches an interaction puts that run's times in its description.

When a change makes an interaction faster, set its `ci` time from the job's uploaded report, so it
can't drift back. Each time is the highest median of at least five runs, because the runner swings: the same code
took 91 ms for a new grain in one run and 158 ms in another. One run is too little to set them.

## Every interaction

Measured on 2026-11-25, Release builds of 0.8.64 to 0.8.68, Mac mini M4, 60 Hz. Median and checked time
in ms. These are the "before": the probe changes no behaviour. Each fix adds its "after" here.

| Interaction | What you do | Median | Checked | Issue |
|---|---|---|---|---|
| `menu.firstShortcut` | ⌘→ (Seek Forward, found by the menu bar's own lookup) as the first key after launch, timed once; ⌥⌘S before #962 | 69-110 → 34-48 (⌥⌘S) → 27-44 (⌘→) | 69-110 → 34-48 (⌥⌘S) → 27-44 (⌘→) | fixed in #862, #962 |
| `playback.toggle.key` | Space pauses or resumes | 40-48 → 31-34 → 29-31 | 43-50 → 32-36 → 30-38 | #678, #726§ |
| `playback.toggle.click` | Click the play/pause button | 39-47 → 31-35 → 32-34 | 41-47 → 35-38 → 33-42 | #678, #726§ |
| `playback.toggle.mediaKey` | A media key pauses or resumes Spotify: screenshot mode's stand-in player pauses itself in its page, which reports it to the app as Spotify's does | 24-27 | 26-27 | new in #651 |
| `playback.next` | ⇧⌘→ skips to the next song | 37 → 46-48 → 31-37 | 39 → 50-51 → 34-40 | out of `known` in #704 (fixed in #687, was never; over 50 again at the probe's full window size since #801)¶ |
| `playback.previous` | ⇧⌘← goes back a song | 38 → 31-38 | 39-53 → 35-44 | out of `known` in #894 (#704; was never; shows at once since #687)¶ |
| `playback.seek` | ⌘→ jumps ahead in the song | 24-30 → 24-29 → 20-24 | 30-46 → 26-45 → 21-36 (51 once) | out of `known` in #730, thanks to #997 (was never) |
| `playback.shuffle` | ⌥⌘S turns shuffle on or off | 38-55 → 25-33 → 21-24 | 42-59 → 26-35 → 22-32 | #730 (was never) |
| `playback.repeat` | ⌥⌘R changes repeat | 41-58 → 25-34 → 24-29 | 44-60 → 26-43 → 29-39 (44 once) | #730 (was never) |
| `playback.like` | Click the heart in the player bar | 23-26 → 22-23 | 25-30 → 23-24 | new in #976; the heart turns at once, the service is asked after; one heart with the pop-out's since #1003 |
| `playback.like.key` | ⌥⇧B likes the playing song: it clicks the same heart | 21 | 23 | new in #1064 |
| `palette.open` | ⌘K opens the command palette | 79 → 26 | 88 → 36 | #671 |
| `palette.type` | Typing a letter in the palette | 71* → 41 → 37-46 → 35-42 → 39-43 | never → 44 → 42-49 → 38-45 → 43-49 | #671; less work in #1289; off the list in #1359: up to 16.7 ms of it is the wait for the display, which a real key has too (four runs, load 18-279) |
| `palette.close` | Esc closes the palette | 72 → 37 → 29-43 | 78 → 46 → 37-45 | #671, #949 (12 runs, load 4-200) |
| `sidebar.toggle` | ⌘S hides or shows the sidebar | 81 → 43 → 40-51 | 83 → 43 → 51-54 | #672, now #873 (at full window size) |
| `queue.toggle` | ⌥⌘Q opens or closes the queue | 72 → 52 → 34-38† | 77 → 61 → 35-50† | fixed in #673 |
| `look.open` | View › Edit Look… opens or closes the look panel | 29-30 → 29-31 → 23-24 | 39-40 → 41-49 → 24-25 | new in #1205; fixed in #1289 (33 at load 25) |
| `look.color` | A color moved on Edit Look's field with the panel open: the whole app takes it, frame by frame while dragging (a drag changes no setting until it ends) | 51 → 45 (load 26, panel closed); 45 (load 8-11, panel open); 48-54, the same with a look of my own saved (six runs, after merging main) | 53 → 45; 47; 50-70 | new in #1205, listed for #1244 |
| `look.grain` | Edit Look's grain slider moved with the panel open: the grain changes on the whole app | 52 → 44 (load 26, panel closed); 44 (load 8-11, panel open); 48-56, the same with a look of my own saved (six runs, after merging main) | 55 → 45; 46; 50-66 | new in #1205, listed for #1244 |
| `lyrics.toggle` | ⌥⌘L opens or closes the lyrics | 37 → 35 → 39-47 → 28-35 | 40 → 38 → 44-53 → 32-43 | fixed in #674 (was 114 / 123)‡, #870, #1289; over 40 once in three runs with eight cores busy |
| `lyrics.toggle.frames` | The slowest frame of the lyrics' 0.22 s fade after ⌥⌘L (held to one refresh, 16.7 ms) | 41 → 14-21 → 7-8 per pass; 16 → 7-9 → 14-17 → 8-9 per refresh | 42 → 15-34 → 10-12 per pass; 20-26 → 14-16 → 16-20 → 10-12 → 10-15 per refresh | #752‖, #933, #987, #1363; fixed in #1411 |
| `page.search` | ⌘F opens Search | 86 → 25-27 | 89 → 28-30 | fixed in #701 and #799° |
| `page.back` | ⌘[ goes back a page | 41-62 → 35-38 → 24-28 → 26-27 | 45-63 → 38-48 → 30-42 → 26-40 (44 once) | #730, #799°, #675 (was never) |
| `page.currentSong` | ⌘L goes to the song that's playing: the sample song plays from no list in Wax, so its album page opens. Every try starts on Home's page, not only with Home's row selected: before #1316 tries 2-8 started on the album and timed one frame | 17 → 66 → 24-30 | 17 → 80 → 28-38 | new in #1062, timed for real in #1316, fixed in #1325 (see below) |
| `album.libraryButton` | Add / In Library on an album page (the button turns before the service answers). The header is a SwiftUI list row, outside the in-app accessibility tree, so the probe runs the button's action, as for `list.sort` | 38 | 39 | new in #1069 |
| `page.sidebarClick` | Click a playlist in the sidebar | 60 → 34-45 → 31-34 | 66 → 46-55 → 34-45 | #799°, fixed in #675 (see below) |
| `playback.toggle.longList` | Space with the 1000-song playlist open | 40-52 → 30-36 → 31-35 | 44-63 → 31-48 → 32-45 | #678, #726§ |
| `list.scroll` | Scrolling a 1000-song playlist | 30 | 37 | |
| `settings.open` | ⌘, opens Settings (Settings on screen) | 99 → 43-53 → 25-28 | 113 → 46-61 → 26-32 | fixed in #676 |
| `menu.pinAfterClick` | ⌥⌘P 0.35 s after a click selected a song (the pin is there) | 42-54 → 31-41 → 36-44 → 21-24 | 43-67 → 34-49 → 40-49 → 23-38 | fixed in #997 (51 once at load 14); fixed in #1289; `--only` warms up first since #1271 |
| `menu.enqueueAfterClick` | ⌥⌘E 0.35 s after a click selected a song (until the command runs) | 34-42 → 18-21 | 35-46 → 19-21 | fixed in #997 (30 once) |
| `list.removeSong` | Delete on a selected song in the 1000-song playlist: the song leaves the list before the service answers; its rows are numbered anew in the frame after. Since #1127 the list hides the song's row and moves the rows under it up in the key's frame, and the page takes the song out in the next. Runs where the service can remove songs: in screenshot mode the local stand-in for Spotify (#1119). The before is against that stand-in, so Spotify's own time comes on top of it | 264 → 60-83 → 24-25 | 274 → 65-84 → 27-30 | #1121, #1127 |
| `list.moveSong` | A drop that moves the second song on screen one place up in the 1000-song playlist (#543). Moving a row with the pointer runs only with the real mouse, so the probe hands the list the drop the table took and times the list and the page, not the drag: the list moves the row in its own frame and the page's new order lands in the next. Only where the service can reorder | 73 → 19-20 | 74 → 21-22 | new in #1127 |
| `menu.song` | Right-click a song in the 1000-song playlist (its menu opens) | 18-19 | 20-21 | |
| `menu.playlist` | Right-click a playlist in the sidebar | 18 | 19-27 | |
| `menu.album` | Right-click an album on Home | 18-19 | 18-21 | |
| `player.scrub` | Click in the scrubber (the song is there) | 48-57 | 55-61 | #798 |
| `player.volume` | Click in the volume slider (the volume is set) | 48-55 | 55-62 | #798 |
| `player.volumeKey` | ⌘↑ or ⌘↓ turns the volume up or down a step (the slider moves) | 23 | 24 | new in #1063 |
| `page.artistFromSong` | Click the artist under the song in the player bar (the artist's page opens) | 52-55 | 59-64 | #798 |
| `queue.clickPlaying` | Click the playing song in the queue (it shows selected). The list refused to select it before, and a double-click gesture on every queue row held each click back until macOS knew it wasn't the first of two. Since #1261 a selection change builds no queue row's song and menu again, since #1328 it doesn't run the list at all ※ | never → 382 → 41 → 41-44 → 39-40 → 38-41 → 27-29 | never → 397 → 48 → 46-57 → 40-43 → 41-55 → 28-35 | new in #1218 (#1215), fixed in #1261 and #1328 |
| `queue.upToPlaying` | ↑ from the first song of Up next in the queue (the playing song shows selected) ※ | never → 39-41 → 40-47 → 37-39 → 36-40 → 26-27 | never → 41-53 → 45-55 → 40-46 → 37-50 → 27-35 | new in #1218 (#1215), fixed in #1261 and #1328 |
| `queue.playNow` | Play Now on a song in the queue (the bar shows it starting) | 29 | 33-36 | |
| `page.play` | Click Play at the top of the 1000-song playlist (the bar shows it starting and the sidebar marks the playlist). The button is found by place, beside the cover above the list. Its `ci` limit starts from `queue.playNow`'s, until CI has timed it | 34 | 40 | new in #1469 |
| `switcher.open` | Click the service switcher (its list opens) | 21-22 | 26-27 | |
| `service.switch` | ⌃1 / ⌃2 switches to the other service (it shows with its sidebar's playlists) | 81-95 | 92-102 | #939 |
| `playback.toggle.mediaKey.appleMusic` | A media key pauses or resumes Apple Music: screenshot mode's stand-in player pauses itself and sends the change notice MusicKit sends | 23 | 24-26 | new in #1259 |
| `queue.remove` | Remove on a song in Apple Music's queue (its row has left the panel) | 39-40 | 41-45 | |
| `palette.pick` | Return on a highlighted palette result (palette closed, the playlist selected in the sidebar) | 48-50 → 32-42 | 50-60 → 38-45 | #799° |
| `palette.pin` | ⌘↩ on a highlighted palette result (the pin is there) | 67-76 → 23-38 | 74-79 → 33-41 | #797 § |
| `settings.colorScheme` | Click Light or Dark in Settings (the main window has turned) | 158-164 → 109-122 | 168-178 → 123 | #796¶ |
| `settings.language` | Click another language in Settings (the app speaks it) | 157-169 → 109-112 | 162-177 → 119 | #796¶ |
| `settings.font` | Click another font in Settings (the switch shows it; the windows follow right after) | 25-26 | 26-30 | new in #1206 |
| `settings.font.everywhere` | Click another font in Settings (every window draws from it) | 74-85 | 91-106 | #796¶, new in #1206 |
| `settings.shortcut` | Press a new shortcut in Settings' Keyboard page (the field shows it) | 94-96 → 21-29 | 102 → 36 | fixed in #815 |
| `lyrics.scrollKey` | ↑ in the open lyrics, the first press since they opened (the list has moved) | 35-41 | 42 | new in #1365 |
| `popOut.scrollKey` | The same key in the pop-out. Each try closes it while the key still glides, and that glide used to come back with the window and hold up the next key; since #1409 each opening has a new list, and the check no longer presses while the song moves to its next line (ten runs, load 22-50). | 33-34 → 34-57 → 35-41 | 35-49 → 37-124 → 36-47 | new in #1370, fixed in #1409 |
| `lyrics.holdLine` | Holding the lyrics, drag one line further (the next line is held) | 42-44 | 45-47 | |
| `lyrics.holdRelease` | Let go of the held lyrics (the hold ends, the timing is saved) | 41-43 | 42-45 | |
| `popOut.open` | Pop Out Lyrics opens the pop-out again after ⌘W (its window is there) | 55-60 → 26-28 | 58-61 → 27-29 | new in #1418 ⌂ |
| `popOut.open.lyrics` | The same, until its lyrics are on the current line | 77-86 → 27-28 | 88-95 → 27-29 | new in #1418 ⌂ |
| `popOut.toggle.click` | Click Play/Pause in the pop-out (in front, as after a first click on it) | 35-43 → 40-51 → 37-47 → 32-33 | 36-47 → 43-58 → 40-52 → 33-42 | #977; fixed in #1289 |
| `popOut.resize` | A two-finger swipe grows or shrinks the pop-out, until the glass starts to move | 25-33 | 29-35 | #977 |
| `popOut.resize.frames` | The slowest frame of that resize, every step both ways since #993 (held to 16.7 ms) | 9-19 → 15-18 → 10-12 | 19-28 → 22-26 → 11-14 | #977; fixed in #993 ‡ |
| `popOut.widen` | Drag the glass's right edge 160 pt wider or narrower over 0.4 s, a move every 8 ms (the glass's width changes) | 36 → 39-45 | 50 → 45-52 | new in #1131, listed for #1148 (Release runs, load 4-9) |
| `popOut.widen.frames` | The slowest frame of that drag (held to 16.7 ms) | 29 → 18-20 | 21-28 | #1131, listed for #1148 ‡ |
| `popOut.holdLine` | The same drag in the pop-out | 40-43 | 44-52 | #879 |
| `popOut.holdRelease` | Letting go in the pop-out | 38-45 → 36-41 | 43-50 → 38-44 | #879 ¶ |
| `popOut.strip.holdLine` | The same drag in the pop-out's one-line strip | 22-34 | 25-36 | |
| `popOut.strip.holdRelease` | Letting go in the strip | 39-49 → 32-34 | 52-62 → 36-38 | fixed in #867 ¶ |
| `dock.toggle` | Choose Play/Pause in the Dock menu, timed from building the menu (the Dock asks for it when it opens) to the bar showing the change | 24 | 24 | #1057 ◊ |
| `dock.next` | Choose Next Track in the Dock menu (the bar names another song) | 32 | 35 | #1057 ◊ |

⌂ SwiftUI takes the views out of a window that closes. Putting them back took 18 ms before the window
was even ordered in, and the lyrics, a new list for each opening since #1409, were first drawn at the
top of the song and reached the current line a frame or two later. Now closing the pop-out only hides
its window: the views stay in it, the next opening's list is built right after it closes, and nothing
in it follows the song until it opens again. The window and the lyrics come in one frame.

That alone still took 56-59 ms: the pop-out took the keyboard from the main window in the same frame,
and the main window was drawn again as an inactive one before it. Now the pop-out shows first and takes
the keyboard right after that frame. Taking turns within two runs, 8 tries of each kind a step: 22-34 ms
this way, 59-89 ms with the keyboard at once. While another app has the keyboard there is nothing to
draw again, and the slow way looks fast too (28 ms), so these steps only count on a desktop nothing
else is using. Release runs on the Mac mini on 2026-12-25 and 26: two before (load 19-25), five after
(load 9-24). The first opening after launch still builds the window and isn't timed.

※ Three Release runs each of 0.8.270 and of the fix, on the Mac mini on 2026-12-20 (load 4-11
before, 12-23 after), with only these two steps. A Time Profiler trace of them showed what a selection
change cost: the queue's list gives every row on screen its view again, and every row ran its whole
body, menu included, because its closures are new each time the panel runs, so SwiftUI never found
one unchanged; the panel's header ran with them. About 18 ms of main-thread work per click or arrow
key before the frame. Now a row's song, menu and VoiceOver text are one view compared by what they
show and act on (the songs its menu acts on included), the row's background stays outside it, and
the header is a view of its own. In the 12-song queue of `QueuePanelTests` one ↑ ran no row's song
and menu again; before, it ran every one of them.

That left about 23 ms of main-thread work, so a busy Mac still took the two steps over 50 ms (#1328).
The selection was view state of the panel: each change ran the panel and its list, and the list
then set up and laid out every row on screen again even though no row had changed. Now the list
writes the selection into an object the rows' backgrounds follow, so neither the panel, the list nor
its rows run; the table shows the selection by itself and only the backgrounds of the two rows it
moves between are drawn again. The rows' right-click menu is the list's, as in the song lists. A
trace of ↑ shows about 11 ms of main-thread work. The last two times in the table are from Release
runs on the Mac mini on 2026-12-22 taking turns: main (nine runs, load 11-44) and this change (four runs,
load 8-27). Three more in a row at a load of 43-48 the same evening: checked 31.0, 43.4 and 31.2 ms for
the click, 30.9, 32.9 and 29.7 ms for ↑.

◊ From one Release run of 0.8.209 on the Mac mini under load 15-24 on 2026-12-09. The Dock draws its menu and takes the click itself, out of the app's reach, so the probe builds the menu the way the Dock asks for it and runs the chosen item; the Dock's own open animation isn't timed.

`service.switch` and `queue.remove` (#805) run on screenshot mode's Apple Music stand-in, which
answers from memory, next to the Spotify one, and come last, since they leave Apple Music on
screen for a moment and its player with a queue. They're from three Release runs of 0.8.160 with
only those two steps on 2026-12-03, on the Mac mini under load 15-47. Each switch try presses the
key of the service that isn't on screen, so 8 tries end on Spotify. The first switch of a run
builds Apple Music's space for the first time (190-240 ms, #939 too); the probe makes that one
untimed before its first try, so the one try the check drops is left for noise. Every timed switch
goes to a space that is built and loaded and still takes 75-100 ms: the window's own work (#939). For Remove
the probe switches to Apple Music, plays the stand-in's 18-song playlist and opens the queue
(untimed), then picks Remove from the first song's menu under Up Next. Up Next lists at most 20
songs, so the playlist fits in it and each removal leaves a row less; with more, a removal would
bring the 21st song up and the list's length wouldn't change.

`playback.toggle.mediaKey.appleMusic` (#1259) runs between them, on the same playlist: Apple
Music's player takes a media key by itself, and the app only hears of it through MusicKit's change
notice, after which the session reads the player and the bar changes (#645). The stand-in pauses
or resumes itself and sends that notice a turn of the main queue later, as MusicKit's does, and
the time runs until the bar shows it. Its times are from two Release runs of 0.8.269 with only the
Apple Music steps and the Spotify media key on 2026-12-20, on the Mac mini under load 11-15.

The six timing hold rows (#640, #858) are from five Release runs of 0.8.130 on 2026-12-02 with
only those steps, on the Mac mini under load 9-70 (the first run's strip times left out: a setup
bug the final probe doesn't have). Holding the lyrics to fix their timing starts 400 ms after a
right press on purpose, so a short right-click still opens its menu; that wait isn't timed. Before
each try the probe presses the right button on the lyrics and moves the pointer sideways past the
drag slop, which starts the hold at once without moving the lyrics. Then it times one drag of a
line's height (up, or back down when the last line is held), from the drag event to the first
frame that shows the next line held, or the release, to the first frame after the hold ended with
the song's new timing saved. After each try it forgets that timing, so nothing stays shifted. The
lyrics come from LRCLIB as in any screenshot-mode run, so these steps need the network. The
pop-out is opened from the menu command and set by the probe to its size with lyrics, then to the
slim size for the strip (#977), and put back as it was afterwards. In the lyrics view both stayed
under 50 ms in every run. In the pop-out they went over it in some runs, the strip's release in
every one (#867).

‡ Until #993 the window changed size with the glass: at once at the start of a grow, and around
the smaller glass at the end of a shrink. A window that changes size gets a new backing, and that
frame took 18-30 ms. Now the window keeps one size, room for the biggest glass and its shadow, and
the glass grows and shrinks inside it; it only moves when the glass would run off the screen. The
window draws no shadow of its own (it outlined the whole window around a smaller glass), the glass
draws one. A Time Profiler trace of the resize then showed every frame laying out the whole pop-out
again, and AppKit working out which parts of the window move it each time any AppKit view in it
changed size. The pop-out is now laid out once at the biggest size, and the glass's outline, rim,
shadow and tint, the lyrics' visible part and the controls' place change as drawn: as stretched
bitmaps, masks and a scale. The window is dragged by its glass, the app moving it with the pointer, since the hidden title
bar's strip, the only part AppKit drags by, now lies over the clear room above it (SwiftUI's window
drag held the window 17 pt under the menu bar; macOS holds a titled window's top at the menu bar
either way, so the pop-out applies that rule to the glass's top instead and the glass parks flush
under it, #1045). The probe now steps through every size both ways (lyrics, medium,
slim, medium, lyrics). Release runs on 2026-12-09 at a load average of 4-10, the first two taking
turns with main: medians 15.6, 15.2, 17.6 and 15.4 ms, checked 23.9, 25.3, 26.4 and 22.4 (main,
lyrics and medium only: medians 25.0 and 23.9, checked 26.7 and 24.8). Most frames of a resize then took 7-12 ms,
with single tries over one refresh. Those tries weren't doing more work: every frame of them took a
whole refresh, about 5 ms of it on the processor and the rest waiting. The playing waveform and, on
the way to slim, the times beside the progress bar were drawn again on every frame, twice a refresh.
Each drawing takes one of SwiftUI's few drawing buffers, and once they had run out, each frame waited
for the display to give one back. Now the waveform holds still while the glass changes size, and the
controls fade as one picture, so nothing is drawn again (since #1415 the waveform moves without being
drawn at all, through Core Animation, so it no longer has to hold still): Release runs on 2026-12-25, medians
10.1-12.2 ms, checked 11.4-13.5 (main the same day: medians 10.6-14.3, checked 12.7-20.8). The glass's width (#1131) works the same way: the window keeps
room for the widest glass and only the glass gets wider or narrower inside it. While the window
itself followed the pointer, the drag's slowest frames took 25-30 ms. What a drag's frame still
costs is laying the pop-out out at the new width, which the lyrics need to wrap to it, so
`popOut.widen` and `popOut.widen.frames` are listed for #1148.

¶ Letting go saves the song's timing in the shared store. Until #867 every view that read the store
was built again when it changed: the whole pop-out (its header, controls and background, not only
the lyrics), and the main window's lyrics, kept built while closed (#674). Now only the lyrics'
position reader follows it, and only while the lyrics show. The "after" times are three Release
runs of 0.8.132 with the six hold steps on 2026-12-02 (load 8-13). A full pop-out's line step and
the rest of its release are the list restyling every line (#879).

§ Play/pause had crept up to 45-49 ms (#726), close to the line and over it in some runs with
the long playlist open. Nothing after 0.8.68 made it slower. The table's 36-38 ms came from one
night (2026-11-25) while this probe was still being written, and its first run that night, on
0.8.62, gave 40 / 53 ms. 0.8.72 and 0.8.73 measured back to back on one afternoon gave 39-43 ms,
and three runs of main (0.8.105) medians of 40-54 ms. Play/pause had always sat between the high
30s and the low 50s, depending on how busy the Mac was.

What kept it near the line was work the bar had done for weeks. It built its title and volume
again on every press (#678). And on a play or pause SwiftUI asked its layout for its size, its
placement and its alignment guides at the bar's width. Each answer measured every part of the bar
again (the song, the buttons, the scrubber, the device menu, the volume), three times per update
at that width plus once more for each of the window's size limits. The bar now works its frames
out once per width until a part changes, and has no alignment guides of its own. Five runs in a
row of this fix alone, on a Mac with a load average of 22-35, gave medians of 35-45 ms and checked
times of 37-48 ms. The table's last times are five runs in a row with both #678 and this fix, on
2026-12-02 under load 4-38: medians 29-35 ms, checked 30-45 ms.

† After #673's first part (median 52, checked 61 on a busy Mac): closing took 36-47 ms, opening
50-61 ms, because it built the queue's list in its first frame. The panel is now built once, two
seconds after the window shows, and stays built past the window's right edge while it is closed, so
both only slide it. Only its place follows the flag: switching its opacity or `allowsHitTesting` with
it had SwiftUI take the list out of the window and put it back, about 10 ms of each press in a Time
Profiler trace. Closed, it doesn't draw in the frame of a skip but once the queue has been quiet
for a second (`QueuePanelFollowing`), and Tab and VoiceOver are switched off and on outside the
frames that close and open it. Once it has slid out the list is hidden (`QueueListTable`): left
showing past the window's edge, its rows made a click on a playlist in the sidebar about 4 ms slower.
The last times are nine Release runs on 2026-12-25 at a load of 5-11, next to 44-48 and 50-57 on main at
a load of 10-16. Six of the nine checked at 35-42 ms, the others at 45.4, 49.5 and 50.1: a try or two in
them took longer, probably the slow wake-up of #1271 above (not traced here). The first opening after launch took 40-54 ms,
72-79 on main.
‡ The middle of five runs at a load average of 3-7 (medians 34-39 ms, checked 36-48 ms). Opening
takes 33-52 ms, the first one too: the lyrics are built a second after the window shows and kept,
hidden and paused, while they are closed. Closing takes 28-52 ms.
At the probe's full 1320×860 window (since #801), where the lyrics use their wide layout, ⌥⌘L
checked over 50 ms again (#870): opening took 52-61 ms. In its frame the lyrics caught up with the
song they had stopped following while closed, the current line, every line's style around it and
the scroll to it, a layout pass of 20-30 ms. They now start following it in the frame after the one
that shows them, while they fade in from nothing. Five runs in a row on 2026-12-02, Release 0.8.134,
load 5-48, taking turns with main: checked 38.2, 38.3, 38.0, 35.6 and 38.5 ms (medians 34-36 ms),
with main at 54.9, 39.5, 49.8, 54.4 and 42.5 ms (medians 38-43 ms) in the runs between them.
Opening takes 28-41 ms. Closed, the lyrics do the same as before, so skipping isn't touched:
`playback.previous` had medians of 39-44 ms in those runs (main 38-42), `playback.next` 38-42 ms
in four of them and 50 ms in the first, right after the load average fell from 48 (main 38-42).
Their tries that came a frame late were #704's (see ¶).
‖ The lyrics fade in and out over 0.22 s, and a frame that takes longer than one display refresh
makes the fade skip a step, however soon its first frame came. `lyrics.toggle.frames` times the
main thread's work in every display refresh of the fade (#937). Core Animation commits once per run
loop pass, and each pass is timed from one commit to the next, without the time the main thread
slept in between. A pass counts towards the refresh it started in, by the display link's deadlines:
two short passes in one refresh add up, and a pass that overran into the next refresh stays its own
frame, apart from the pass that runs right after it without a sleep. The slowest refresh counts, and it is held to
one refresh (`budgetMilliseconds` in the report) instead of 50 ms. Before #752 everything ⌥⌘L left
for after its first frame ran right after it: the toolbar's items, the window's name, the player
bar's Lyrics buttons, the page under the lyrics switching off for the keyboard and VoiceOver, the
keyboard moving into the lyrics and the lyrics catching up with the song, 32-42 ms in one frame, and
the menu bar rebuilding in the next two (20-37 ms each). A Time Profiler trace put most of the first
on the window's toolbar laying out its items again (about 20 ms) and the page's cover (about 15 ms).
Now work left for after a frame runs one piece per frame (`AfterThisFrame`), and the toolbar, the
cover (on or off again) and the menu bar follow once the fade has played, where a long frame no longer lands in it. The
toolbar's items swap at once there, so there is no animation of theirs to cut short. For those
0.22 s the menus keep the old Show/Hide Lyrics title and dimming (until #752, about three frames):
⌥⌘L itself reads the lyrics' state when pressed, and a page shortcut like ⌘F in that moment opens
its page and closes the lyrics, as it does once they are closed. Four Release runs of
0.8.153 on 2026-12-03 with only `lyrics.toggle`, on the Mac mini at a load average of 6-53: medians
14.8-16.1 ms, checked 15.2, 15.8, 17.8 and 30.4 ms (main before it: median 40.9, checked 42.0). The
frame right after ⌥⌘L, now only the window's name and the bar's buttons, takes 8-14 ms; the slowest
left come two or three frames in, where by their order the lyrics start following the song
(opening) and the page draws again as it fades in (closing), 12-20 ms each, so on a busy Mac the
fade can still skip a step there.
`lyrics.toggle` itself stays at medians of 33-37 ms.
The wait for the fade is counted from the frame that shows the lyrics, where the fade starts, not
from the press 30-40 ms before it: counted from the press, the toolbar and the menus swapped during
the fade's last two frames. Three more runs with that on 2026-12-03 at a load average of 8-20:
medians 13.8-17.4 ms, checked 16.0, 34.2 and 18.3 ms. Over one refresh in two of three runs, so
`lyrics.toggle.frames` is listed under `known` for #933 (the frames two or three in) at 20 ms: it
fails once it is twice that, as slow as before #752. A frame counts when it starts during the fade,
so one that stalls across its end counts too, however long. Until #937 it timed each run loop pass
on its own, so two short passes that shared one refresh counted as two frames; the times above
and below from before then are per pass. Work left over from a toggle (the toolbar, the cover
and the menus, a frame each after the fade) is dropped once the lyrics toggle again, so it never
lands in the next fade. Four runs with those, and the bar's buttons changing with the fade again, at
a load average of 7-80: `lyrics.toggle` medians 34.7-37.5 ms, `lyrics.toggle.frames` medians
13.6-21.1 ms, checked 15.4, 18.1, 24.7 and 27.6 ms. Three runs of the toolbar swapping at once, at a
load average of 6-19: `lyrics.toggle` medians 31.1-37.1 ms, `lyrics.toggle.frames` medians
14.4-16.0 ms, checked 15.5, 19.8 and 20.8 ms.
What was left (#933) was the window's name. It still changed with the bar's Lyrics buttons during
the fade, to Lyrics and back, and whether it shows at all (Home shows none). The name is part of the
window's toolbar, so the toolbar laid out all its items again. A Time Profiler trace of the slow
frames on closing, 11-18 ms each two or three frames in, put about a third of them there. The name
now swaps with the toolbar's items once the fade has played. Three runs in a row of only
`lyrics.toggle` on 2026-12-07 at a load average of 4-7: `lyrics.toggle.frames` medians 7.1, 8.2
and 7.4 ms, checked 11.9, 12.4 and 9.8 ms (main the same evening at a load average of 9-12:
median 16.6 ms, checked 20.9 ms); `lyrics.toggle` medians 34.9-38.2 ms. Closing has no
frame over 7 ms left. The slowest try is the first open of a song, whose lyrics are laid out for
the first time once they open (about 23 ms, once per song); the checked time drops it.
Counted per display refresh (#937), the same fade is over one refresh again: two passes of 7-8 ms
often share a refresh. Three Release runs of only `lyrics.toggle` on 2026-12-07 at a load average
of 5-8: `lyrics.toggle.frames` medians 15.5, 15.6 and 16.1 ms, checked 26.1, 24.1 and 19.8 ms;
`lyrics.toggle` medians 35.5-43.7 ms. It was listed under `known` for #987 at 26 ms.
Logging every pass of the fade showed what shared those refreshes (#987). The lyrics also grew
from 98 % as they faded in, and a scale reaches their scroll view, an AppKit scroll view under
SwiftUI: every refresh of the opening fade moved its scroll offset and ran a second pass that
laid the lines out again, about 5 ms a refresh, and as a line left the scaled view, one pass of
12-15 ms about 180 ms in. And opening the lyrics loads the song's lyrics and reads the queue
again, mostly to find them as they were: the same lyrics were set again, and the queue set its
items and its loading state (shown nowhere) again, so the lyrics and the page under them
rendered two or three more times in the fade's first refreshes. Now only the opacity fades,
and the lyrics and the queue publish only what changed. Opening refreshes take 4-5 ms in the
middle of the fade (7-13 before), closing ones 2-4 (about 3.5). Three Release runs in a row of
only `lyrics.toggle` on 2026-12-08, at load averages of 20, 41 and 80: `lyrics.toggle.frames`
medians 7.9, 8.6 and 8.5 ms, checked 14.2, 14.5 and 16.2 ms; `lyrics.toggle` medians
39.6-40.8 ms. The first open of a song still takes 27-35 ms once (its lyrics laid out for the
first time); the checked time drops it.
Since #1289 Core Animation plays the fade as one layer, so a long frame no longer makes it skip a step.
`lyrics.toggle.frames` still holds the main thread to one refresh, for everything else that moves
meanwhile. What used to share the first frame, which this line leaves out, now lands in the ones
after it, and with the work spread that thin macOS keeps the main thread on an efficiency core, so the
median went up (8-9 to 14-17 ms). Checked it is 16.4-20.0 ms, at most 3 of them for giving the page the
pointer, the wheel and the keyboard back as the lyrics start to close (before it: 13.5, 15.9 and
18.8 ms). With eight cores kept busy `lyrics.toggle` was 34.1, 38.8 and once 42.5 ms checked. That was
#1363. Logging every pass of the fade with a Time Profiler trace showed three things in it:

- **The keyboard.** Moving it into the lyrics or back to the page updates the focus of every view in the
  window, 12-16 ms, and switching the page on again for it another 10. Both now wait until the fade has
  played, about 0.25 s after ⌥⌘L. While they close, the first key, click or scroll for the page
  brings it back at once and is then sent on to it (`LyricsOverlayController.moveTheKeyboard(for:)`),
  and another page (⌘F, a sidebar row) is on from its first frame. While they open, a key goes to the
  lyrics instead of the page they cover.
- **What the opening lyrics hold back** was an environment value, and each step that let go of
  something went through every line of the lyrics, 6-7 ms. It's an object now that only the views
  waiting for something follow (`LyricsCatchingUp`).
- **The scroll to the current line** ran every line again in its own frame, 11-15 ms together. The
  scrolling is now a modifier around the list (`LyricsAutoScroll`), and the lines stay as they are: 4-7.

Five Release runs of only `lyrics.toggle` on 2026-12-23, three at a load average of 9-25 and two at
84-130: `lyrics.toggle.frames` medians 7.9-8.6 ms, checked 9.6, 11.6, 10.9, 11.0 and 9.6 ms;
`lyrics.toggle` checked 35.0-39.5 ms.

Some runs on 2026-12-25 still checked 18-58 ms (#1411). Logs of every pass with a Time Profiler trace showed
two causes, and both depend on where the song is:

- **A line of the song started during the fade.** Every line changed its look and the list slid to the new
  one, 18 ms in one refresh and about 9 in each after it, more when macOS keeps the main thread on an
  efficiency core. The lyrics now stay at one position while they fade, once they have caught up with the
  song (`LyricsCatchingUp.holdsPosition`), so a line that starts in those 0.22 s shows right after them. They
  also no longer run in every refresh of the fade.
- **The song ended between two tries.** The next song's title, cover and lyrics cost 21-25 ms in one refresh.
  Together with the first open of a song that made two slow tries of eight. That isn't ⌥⌘L's work, so the
  probe goes back in the song first when less than 30 s are left. A song that ends in the middle of a fade
  still costs that.

Three Release runs in a row with every interaction, load 8-73: `lyrics.toggle.frames` medians 7.4, 6.6 and
4.7 ms, checked 10.2, 15.3 and 10.1 ms; `lyrics.toggle` checked 41.4, 38.9 and 34.0 ms.
¶ At the full window size the closed lyrics followed every skip: their cover, the song's details
and Next in Queue were updated in the skip's own frame. That share is measured, not traced: with
the lyrics not built at all, skips took 33-36 ms median, about what they take now. Now a song or play-state
change while they are closed takes them out of the window before that frame, and they come back
half a second after the songs stop changing (#894). Either service's changes count: while the other
service is the one you hear, the lyrics show its song. Two runs on 2026-12-02, Release 0.8.144, load
11-35, taking turns with main: Previous median 33.4 and 35.6 ms, checked 34.7 and 44.1 (main 41.4 /
48.9, 38.7 / 45.6); Next median 36.4 and 35.2, checked 44.0 and 35.9 (main 40.1 / 44.1, 39.9 /
43.5); ⌥⌘L median 34.8 and 35.4, checked 39.6 and 39.1 (main 35.1 / 37.6, 36.2 / 41.8).
Three more runs in a row the same evening, load 10-19: Previous checked 35.8, 39.5 and 39.9 ms
(medians 31-38), so it comes out of `known`. Next's medians are 33-36 ms, but in two of the runs
one or two of the 8 tries still came a frame late (51.5-55 ms; checked 51.5, 38.7, 41.9), so it
stayed listed under #704 until those tries were found.
A trace of every run loop pass found them. The work was the same in every try, about 18-20 ms, but in
the late ones the key reached the app up to 16 ms after it was sent: macOS holds a key until the
display's next refresh while something in the window is animating. What was animating were the two
times beside the scrubber, a `Canvas` in a `TimelineView` each. Every new second kept the window's
whole view graph redrawing for about 0.12 s. The remaining time changes when the position passes the
song's leftover milliseconds, so it depended on the song: at 0.6-0.8 s it came just as the next
⇧⌘→ did, at 0.25-0.45 s it hid in the title's fade. An AppKit view now draws the times, as it does the
track (#409), and a new second redraws only its own pixels. Three Release runs in a row on
2026-12-25, taking turns with main, load 12-39: Next checked 39.9, 34.8 and 34.5 ms (main 31.4, 41.1
and 36.3), Previous 37.8, 35.4 and 33.2 (main 36.7, 39.2 and 33.7), ⌥⌘L 36.3, 34.8 and 34.1 (main
35.4, 37.7 and 37.2). Three more just before, load 3-9: Next 30.0, 36.6 and 36.0.
`lyrics.toggle.frames` was over its 16.7 ms in some of these full runs, on main too (26.5, 20.7 and
14.3; with the change 22.1, 19.1 and 14.0, and 57.8, 53.7 and 50.4 in the three just before): #1411, fixed since.
Timed with only `lyrics.toggle,playback.next`, four runs each taking turns with main, the change
doesn't touch it: medians 5.2-6.8 ms (main 5.1-6.9), checked 20.2, 7.0, 6.5 and 6.1 (main 8.2, 6.5,
6.2 and 8.7). Next checked 34.9, 34.5, 40.7 and 35.4 in those runs (main 37.6, 41.0, 43.3 and 46.6).
The last twelve rows (#680) are from three full runs on 2026-12-01, Release 0.8.104, on the same
Mac mini while it was busy (load 8-46); the other rows ran a few ms slower than above in those runs
too. A menu counts until it starts showing (see above). The language step checks a word every page
shows, in the app's language.
`settings.shortcut` (#800) is from two Release runs on 2026-12-02, 0.8.107, with only the Settings
steps, on the same Mac mini under very heavy load (load 70-163): medians 93.5 and 96 ms, checked
102 ms in the first. In the second, another app took the keyboard from Wax for four of the eight
tries. Settings' other steps ran at their usual times in the same runs, so the shortcut's time is
not only load.
After #815 (three Release runs of 0.8.107 with only that step, 2026-12-02, load 10-40): medians
20.6, 29.0 and 20.9 ms, checked 36 ms in each, every try 19-37 ms. The field shows the new keys in
the frame of the key press; saving them, refreshing the Keyboard page and the menu bar, and ending
the recording run right after that frame is committed.
Two more Release runs of 0.8.120 with only that step (2026-12-02, load 65-81): median 20.3 ms in
both, checked 20.9 and 34.5 ms.
§ After #797: nine Release runs with `palette.pick` on 2026-12-02 (0.8.120 to 0.8.128, load 7-29).
Medians 23-38 ms, checked 33-41 ms: seven at 40 or less, two just over (40.2 and 41.3) on a busy Mac,
when Return on a result in the same run was slow too (checked 48 and 57; 47-57 over all nine). A pin used to render the app's menu bar, the window from its
root, the whole browser twice, the open page and every visible song row before it showed. Now it
renders the new pin's row in the Library and the pinned item's own row: the views
that show pins read them themselves, and the root and the browser only act on them.
° After #799 (2026-12-07, Release, three runs of each build back to back with only the page and palette
steps; main at load 8-15, the change at load 32-52): where the browser is (the sidebar's selection,
the title's trail and Back) is observed on its own, so a page change first runs only the sidebar,
the toolbar and the window title instead of every view of the browser. Main gave Return on a palette
result 49-52 / 51-66 ms, a sidebar click 56-65 / 62-77, ⌘F 34-41 / 40-45 and Back 30-33 / 37-47; with
the change 32-42 / 38-45, 34-45 / 46-55, 25-27 / 28-30 and 24-28 / 30-42. What is left of a pick is
the palette's own close: Esc alone took 42 / 49 in the same runs. These steps end when the sidebar
shows the new place, not when the page's songs do. Timed to the songs instead (three runs of each,
alternating, load 5-11), a sidebar click took 89-103 / 98-114 on main and 71-79 / 76-94 with the change,
and a pick 74-85 / 89-93 and 73-81 / 81-95: the page doesn't come any later.
Back stayed listed with #675 then: its checked time was 30-42 across those runs, and a listed step comes off at
40. On CI's runner the change gave medians of 27-52 for ⌘F, 23-29 for Back and 35-62 for a sidebar click over
four runs, so their `ci` times are the slowest of those with half again on top: 78, 43 and 93 (were 104, 79
and 129). A pick's medians there swung from 44 to 161 with the same code, so its 168 stays.

After #675's last part (2026-12-25, Release, four runs, load 8-11): a sidebar click shows at 31-34 / 34-45
ms (median / checked), and it and Back are off the `known` list. A Time Profiler trace of 32 clicks gave
19 ms of Wax's own work per click. Three things in it had nothing to do with the click:

- Each row had a right-click menu of its own, and macOS builds the pressed row's whole menu on a plain
  click too, to find out whether the row wants the click: 4 ms. The list has one menu for all its rows now,
  built when it opens (`SidebarRowMenu`), as the queue has since #689.
- The sidebar observed its selected row, so it built every row again for each click. Only the list
  around the rows follows it now (`SidebarSelectionList`): about 2 ms.
- The sidebar's and the song list's click watchers each looked up what was hit, through the whole window.
  They share one lookup per click (`ClickedView`).

What still takes a try over 40 is the wait before Wax gets the click, up to 15 ms now and then (below).

After #1325 (2026-12-23, Release, three runs, load 6-8): ⌘L from Home shows the album's loading page
at 24-30 / 28-38 ms (median / checked), from 66 / 80, and no try took over 39. Four things were in
the way:

- The title and Back changed first, and the page only a turn of the run loop later, so they took a
  frame of their own ahead of it. An album's page now changes in the same turn.
- What the page shows (`BrowserPageState`) is observed on its own now, like where the browser is
  (#799): a new page ran the window's body, the sidebar and the toolbar before it could show.
- The sidebar observes only its selected row, so a page that leaves the row alone doesn't run it.
- Taking Home down was half of what was left. The page left for a load is hidden under the loading
  sign in the first frame and comes down in the next one (`BrowserDrawnPage`).

The identity that makes each loaded page start fresh (`BrowserDrawnPage.Page.visit`) stays inside a
stack of its own. On the column itself it reached what is laid over the page: every load threw the
closed lyrics (#674) away and built them again a second later, about 30 ms that a key press could land
on.

A try now and then still waits up to 15 ms before Wax gets the key or click, on main too: a stack
sample showed the main thread asleep then, with the event still on its way.

¶ After #796's first part (2026-12-02, two Release runs at load 13-23; in the second, another app
held the key window for three tries of each step, so only the first has a checked time): a settings edit no longer
re-runs the app's scenes and rebuilds the menu bar (an unrelated setting took 59 ms, now 33-35),
Light or Dark is the app's own appearance instead of a preference each window's content hands up,
and the menu bar takes a new language after the frame that shows it in the windows (its own titles
take the store's language, so nothing in it reads the language the way views do). With Settings
closed, Light or Dark takes 74 ms (was 144) and a new language 75 ms (was 98). The rest is SwiftUI
drawing the main window and the Settings page again: resolving every text anew, working out the
window's smallest size from its content, and laying it out.
\* Run on its own; after the palette had been opened and closed 8 times, the letters never reached
the field: ⌘K while the panel was still fading out brought that panel back without focusing its
field. "→" is the time after #671, measured on 2026-11-25 in the same full run.
"never" means nothing changed on screen within 3 s in any try. Next and previous count once the
player bar names another song, or for a previous more than 3 s into a song, shows it again from
its start. Since #687 the bar shows that at once, from the songs Spotify's page lists around the
current one, and settles on what Spotify reports. Screenshot
mode's player never moves for a skip, so it lists more songs around the current one than Spotify's
two, and a run of skips keeps finding the next one.
Settings after #676: the window is built once after launch and kept, so ⌘, only shows it, and
it takes key right after the frame that shows it. The first ⌘, after launch went from
about 250 ms to 42.
Until 2026-12-25 it took key from a main queue block, which the run loop still runs before it
commits the frame: a time profile had the key change (11 ms) and the main window's redraw as
inactive inside ⌘,'s own frame, 38 ms from ordering the window in to the commit. Held with
`MainRunLoop.afterThisFrame` instead, three runs at load 10-14 took 25-28 ms, 26-32 checked.
Play/pause was measured again with the probe's fixes (the clock starts at the first input, and a
try's timer no longer ends a later try): every press showed, and one try in 8 reached 43-52 ms.
Seek, shuffle, repeat and ⌘[ are from 2026-11-25 with #677, on a Mac mini under load 5. Before it
they never showed: the probe's keys never reached SwiftUI's menu bar, and on the Mac mini's Swiss
German keyboard ⌘[ is ⌘ö. Once they did, shuffle and repeat took 65 ms and ⌘[ 58 ms, because every
change rebuilt the menu bar inside the frame that showed it and the next shortcut first brought
the menu bar's items up to date. The menu bar now hears of a change once, right after that frame,
and updates its items then. The lower times are from one run under load 5; on the final #677
branch, three runs under load 3-7 gave the higher ones. Play/pause was at 45-47 ms on main too
(#726, fixed since: see § above), so that's not only load. Shuffle, repeat and ⌘[ stay on the `known` list until #730 gets
them to 40 ms checked, and so does seek: it passes, but its checked time reached 45-46 ms in two
runs, too close to 50 for the list's 40 ms rule (#678).

Play/pause after #678 (2026-12-01, three runs each of the old and the new bar taking turns, on a
Mac mini under load 9-51): about 10 ms less per press. The bar built views again on every press:
the title swapped between a row with Paused and one without, which built the title three times
over inside a `ViewThatFits` and measured it again, and the volume control ran again with the bar
and built its slider and its compact button anew to measure them. The title row now keeps the
title and Paused and only places them, and the volume runs again only when the volume changes. The
old bar went over 50 ms in one of the three runs; the new one's highest checked time was 48 ms,
once, with the long playlist open while the Mac was under load 22.

After #675 (same Mac, with other builds running beside it, so all four times are higher than the
table's): ⌘F to Search went from 94 / 110 to 36 / 39 ms, a sidebar click from 82 / 88 to 51 / 54.
A page change set some twenty of the palette's and the lyrics' values to what they already were,
and each set re-rendered the window from its root and rebuilt the menus; the player bar was also
built again on every page change. What's left of a sidebar click is SwiftUI's sidebar list: it
updates the browser twice for one selection.
A sidebar click never showed on CI's runner (#688): its window is too narrow for the sidebar and
the queue side by side, so the queue step before it left the sidebar folded away, and the probe
clicked a row of the page's list instead. The probe now brings the sidebar back (untimed) before it
clicks. On the runner it then showed in all 8 tries of two runs, medians 73 and 86 ms; its `ci`
time is the slower one with half again on top, 129 ms.
On CI's runner ⌘F to Search went from 370 ms to 46-69 ms (median of three runs). The runner's
speed swings between runs (the lyrics toggle's median went from 351 to 793 ms with the same code),
so its `ci` time is the slowest of those medians with half again on top, 104 ms.
On the Mac, ⌘F's median is under 50 ms (43-45 ms with other builds running), but the try that's
checked is still 50-52 ms under load, above the 40 ms a listed interaction needs to come off the
list, so it stays listed at 52 ms with #675.

The "→" times for these four are from #730, 2026-11-26, ten runs on a Mac mini shared with other
builds (load 4-25). Two things made shuffle, repeat and ⌘[ slower than seek:

- **The menu bar's search.** They are menu-only commands, so their keys went to the menu bar,
  which looks through every menu and brings SwiftUI's items up to date before it runs one: 15-23 ms
  from the key to the command, where a keymap shortcut runs from the key monitor in under 2 ms. The
  key monitor now runs these three items itself (`MenuOnlyShortcuts`): the same item, only when it
  is enabled, with the key its menu shows.
- **The whole window drew again.** The menu bar's state (shuffle's checkmark, repeat, whether Back
  is enabled) is mirrored on the window's command palette manager, and the window's root view
  observed the scene that passes those changes on. So each change ran the root view's body and,
  under it, the whole browser's, in the frame that showed the change: 20 ms instead of seek's 5.
  The root view now keeps the scene without observing it.

Shuffle and repeat are off the `known` list. Shuffle stayed at or under 40 ms checked in all ten
runs, and repeat in the five on the final code (it reached 43 ms once in the five before the player
bar change). ⌘[ is at 35-38 ms median, but its checked time still reached 42-48 ms in some runs:
what's left is the page change itself (the browser's body runs again and draws the sidebar and the
page a second time), the same work as ⌘F and a sidebar click. It stays listed, at 47 ms, with #675.

Again on top of #675's page-change work above (2026-11-26, five runs in a row, load 3-4, median /
checked): shuffle 30-31 / 30-33 ms, repeat 30-31 / 31-34, seek 28-29 / 29-45, ⌘[ 31-40 / 38-45.
Shuffle and repeat stayed under 40 checked in all five; ⌘[ only in two, so it stays listed with #675.
On main of 2026-12-01 (with #674's lyrics work), five more runs in a row under load 10-33: shuffle
27 / 27-37 ms, repeat 28-31 / 29-39, seek 25-27 / 26-43, ⌘[ 31-32 / 43-49.

Seek stayed listed then. Its median was 24-29 ms, but its checked time still reached 45 ms now and
then, also in one of these five, at load 3.

Seek is off the list since 2026-12-25 (#730). ⌘→ was thought to run from the key monitor; it goes
through the menu bar's search. What made some tries slow was the search bringing SwiftUI's menu items
up to date first, and since #997 the warm-up has done that before the key comes. With the warm-up
switched off and on in turns (Release 0.8.314, five runs each, load 5-17), seek's checked time was
30-35 ms without it and 21-25 with it, and 21-34 in all fifteen runs of main that day. Running ⌘→
from the key monitor as well changed nothing (20-22 ms median both ways), so it stays with the menu bar.

⌥⌘S still went over 40 ms checked in three of those fifteen runs (43-45). Its press also put Up next
in its new order, in the frame that shows shuffle on or off, and every view with the queue in it ran
again for that, the closed lyrics page included. The order now follows right after that frame
(`MainRunLoop.afterThisFrame`), and so does the queue's refresh, which publishes that order too:
Apple Music's shuffle call returns at once, so its refresh came inside the frame. Main and the
change taking turns, five runs each: median / checked 28-33 / 28-45 ms before, 23-24 / 24-32 after.
⌥⌘R, which reorders nothing, stayed at 24-29 / 29-37.

Nine more runs of all four with the change (load 7-36), checked: ⌥⌘S 22-32 ms, ⌘→ 21-36 (but 51 in
one, where two tries in a row took 100 and 51 ms while the load jumped to 33), ⌥⌘R 33-39 (44 in one),
⌘[ 27-40 (44 in one). Each stayed at or under 40 in at least five runs in a row; all four together
in four.

Clicks in the player bar after #678 and #726 (2026-12-02, Release builds of 0.8.116 with and
without #798's volume model taking turns, five rounds of 8 tries each, on a Mac mini under load
5-110): the scrubber is at 29 ms median (3 of 40 tries over 40 ms) and the volume at 39 ms (14 of
40 over 40 ms). The artist link stays at 52-57 ms: a cached artist's page is built in full in the
click's frame.

- The volume has its own model (`PlaybackVolumeModel`, like the position's since #409), which only
  the slider reads (#798). Before, every new value, each step of a drag too, re-rendered the whole
  bar and every view that watches the player. The click itself didn't get measurably faster (38.4
  ms median against 39.3).
- Seeking in the release's own turn (`Task.immediate`) instead of the next one was tried and made
  the scrubber slower in every round (31 ms median against 29, 9 tries over 40 ms against 3): the
  seek already shows in the click's first frame. Opening the artist in the click's own turn made
  that click slower too (98 ms), since the page then also finished loading before the first frame.

Next song and the sidebar at the probe's full 1320×860 window (2026-12-02, Release 0.8.134, three
runs of 8 tries each, load 5-8, median / checked): ⇧⌘→ 46-48 / 50-51 ms, ⌘S 40-51 / 51-54. Both
were measured under 50 on a smaller window before #801 sized it. They're listed again:

- ⇧⌘→ pays for the lyrics built ahead and kept in the window while closed (#674): with them off its
  median drops to 33-36 ms, though single tries still reach 48-50. That's the same cost as ⇧⌘←,
  so #704 tracks both. Taking the closed lyrics out of the window during skips (#894) brought both
  medians to 31-38 ms and ⇧⌘← out of `known`; ⇧⌘→ followed once its late tries were found (#704).
- ⌘S isn't the lyrics: with them off it stays at 42-44 ms median. A Time Profiler trace of 80
  presses shows one layout pass of 22-27 ms in the frame that shows the sidebar, almost all of it
  SwiftUI updating the window's view graph at the new width. Wax's own view bodies in that pass
  take about 3 ms (the browser's 0.7 ms, the Home cards and rows under 1 ms), and the sidebar list
  reconfiguring its rows another 2.5 ms. So there's no single piece to cut; #873 tracks it.

## Launch, and everyday use with a look of my own

A look of my own (View › Edit Look…, #1205) must not make Wax open or run slower than the Wax look
(#1236). Screenshot mode takes the look with `--look` (#1210), so the same probe ran both ways, with
the look from #1236: two colors (hue 0.05 at reach 0.8, hue 0.9 at reach 0.6), transparency 0.6,
grain 0.45. Release build of 0.8.268, Mac mini M4, 60 Hz, 2026-12-19, other agents' work on the same
Mac (load 2-37 in the runs below; runs taken during a spike to 80-160 are left out).

**Launch**, in ms after the process started. Eight launches each way on a quieter Mac (left out: two
that waited behind a system prompt, 30 s and 310 s, and one during a load spike), then ten pairs
right after each other (one with the look, one without, in alternating order) while the Mac was
busier, which made every launch slower. These were taken before #1276, up to when macOS called the
window visible, which can come up to about 180 ms after the window is ordered in even with nothing in
front of it, so newer first-window times can be lower:

| | First window, Wax look | First window, my look | Library, Wax look | Library, my look |
|---|---|---|---|---|
| Quieter Mac, 8 each (median, range) | 859 (814-967) | 909 (825-1017) | 1155 (1087-1504) | 1225 (1117-1377) |
| Busier Mac, 10 pairs (median, range) | 1078 (973-1660) | 1154 (818-1718) | 1739 (1283-2374) | 1736 (1221-2320) |

Within a pair the look was 342 ms faster to 128 ms slower to the first window and 609 ms faster to
314 ms slower to the library; the median of the ten differences is 29 and 11 ms faster with the
look. The differences between the medians are run-to-run noise: launching costs the same with a
look. That fits what the look does at launch: some color math and the grain's 128-point tile.

**Every interaction**, median and checked time in ms over three full runs each way (a range where
they differ; a fourth run with the Wax look fell into the load spike and is left out). Nothing is slower with the look beyond the noise between runs: for every interaction
the ranges with and without it overlap, or the look's are lower (`playback.toggle.mediaKey`,
`player.volumeKey`). The closest call is `menu.pinAfterClick`, checked 40-55 with the Wax look and
50-61 with mine, while its medians overlap (38-43 and 40-48). It went over 50 ms in
some runs either way, and so did `popOut.toggle.click` (checked 49-52 and 43-62); `lyrics.toggle`
went over in one run with the look (52), `look.open` in one with it (50.2) and `palette.type` in
one without (50.4). In #1271 ⌥⌘P after a click, `look.open` and `palette.type` stayed within
50 ms in eight more runs each, two of them with the look above saved (⌥⌘P checked 45.5 and 49.0),
at a load of 3-28. The pop-out's Play/Pause and ⌥⌘L still went over in some. The Mac was never
quiet in #1271, and with checked times of 40-49 the other three have little room left on a busy
one, so all five were listed under `known` until #1289 cut their work (`palette.type` until #1359).
`queue.clickPlaying` and `queue.upToPlaying` were over 50 ms in every run, with and without the
look (#1261, fixed since: see ※ above). The others over 50 ms are over it both ways and listed under `known` in
[`scripts/latency-baseline.json`](../scripts/latency-baseline.json).

| Interaction | Median, Wax look | Median, my look | Checked, Wax look | Checked, my look |
|---|---|---|---|---|
| `menu.firstShortcut` | 30-31 | 29-42 | 30-31 | 29-42 |
| `playback.toggle.key` | 30-34 | 30-33 | 32-40 | 33-37 |
| `playback.toggle.click` | 32-36 | 31-33 | 32-37 | 31-38 |
| `playback.toggle.mediaKey` | 28-29 | 24-28 | 30 | 26-29 |
| `playback.next` | 40-43 | 32-42 | 43-48 | 33-49 |
| `playback.previous` | 32-38 | 31-34 | 33-41 | 32-42 |
| `playback.seek` | 22-24 | 23-24 | 23-29 | 25-37 |
| `playback.shuffle` | 30-33 | 30-34 | 30-35 | 34-40 |
| `playback.repeat` | 26-33 | 27-29 | 31-37 | 32-37 |
| `playback.like` | 26-27 | 23-26 | 27-33 | 24-27 |
| `playback.like.key` | 23-25 | 22-24 | 25-27 | 24-25 |
| `palette.open` | 31-33 | 26-31 | 32-43 | 31-44 |
| `palette.type` | 41-43 | 39-45 | 44-50 | 43-50 |
| `palette.close` | 25-32 | 24-33 | 31-38 | 32-41 |
| `sidebar.toggle` | 44-57 | 43-53 | 45-61 | 54-57 |
| `queue.toggle` | 52-56 | 42-52 | 55-65 | 51-59 |
| `look.open` | 32-34 | 31-32 | 42-48 | 42-50 |
| `look.color` | 53-59 | 50-58 | 56-68 | 51-66 |
| `look.grain` | 56-63 | 54-59 | 58-68 | 56-64 |
| `lyrics.toggle` | 41-42 | 40-45 | 45-47 | 42-52 |
| `lyrics.toggle.frames` | 9-13 | 8-10 | 13-15 | 12-16 |
| `page.search` | 30-33 | 28-33 | 34-35 | 29-36 |
| `page.back` | 29-32 | 27-31 | 32-35 | 27-34 |
| `page.currentSong` | 17 | 17 | 17 | 17 |
| `album.libraryButton` | 37-38 | 33-35 | 39-41 | 37-39 |
| `page.sidebarClick` | 46-51 | 41-47 | 54-60 | 47-50 |
| `playback.toggle.longList` | 41-43 | 33-42 | 42-47 | 38-44 |
| `list.scroll` | 32 | 26-32 | 33-36 | 27-33 |
| `list.flick` | 37-41 | 35-41 | 40-44 | 37-44 |
| `list.firstClick` | 37-44 | 37-40 | 41-48 | 39-47 |
| `list.click` | 33-40 | 36-41 | 36-46 | 38-48 |
| `list.shiftClick` | 40-48 | 40-48 | 41-50 | 42-54 |
| `list.shiftDown` | 34-44 | 35-42 | 38-47 | 40-46 |
| `list.down` | 40-44 | 38-48 | 45-53 | 39-51 |
| `list.clickAfterRange` | 39 | 38-42 | 45-48 | 42-52 |
| `list.selectAll` | 45-56 | 42-53 | 46-62 | 44-58 |
| `list.sort` | 44-50 | 45-57 | 45-63 | 49-61 |
| `menu.pinAfterClick` | 38-43 | 40-48 | 40-55 | 50-61 |
| `menu.enqueueAfterClick` | 20-22 | 18-21 | 20-23 | 19-31 |
| `settings.open` | 56-79 | 56-77 | 61-83 | 61-80 |
| `menu.song` | 29-32 | 27-31 | 33-37 | 29-34 |
| `menu.playlist` | 18-19 | 18-19 | 19-20 | 19-21 |
| `menu.album` | 18-19 | 18-19 | 19-20 | 18-20 |
| `player.scrub` | 42-48 | 39-49 | 50-54 | 48-55 |
| `player.volume` | 39-44 | 39-46 | 47-54 | 42-55 |
| `player.volumeKey` | 22-25 | 22-25 | 38-39 | 34-36 |
| `page.artistFromSong` | 63-74 | 52-70 | 67-83 | 54-76 |
| `queue.clickPlaying` | 48-60 | 42-55 | 56-67 | 54-60 |
| `queue.upToPlaying` | 42-52 | 42-52 | 54-58 | 55-65 |
| `queue.playNow` | 23-26 | 23-25 | 27-32 | 24-26 |
| `switcher.open` | 21-24 | 21-23 | 23-29 | 21-24 |
| `palette.pick` | 34-48 | 38-41 | 45-52 | 43-45 |
| `palette.pin` | 27-34 | 30-33 | 33-38 | 35-37 |
| `settings.colorScheme` | 119-126 | 116-131 | 126-133 | 121-141 |
| `settings.language` | 108-116 | 99-119 | 115-120 | 102-128 |
| `settings.shortcut` | 22-24 | 20-31 | 23-38 | 24-38 |
| `popOut.toggle.click` | 40-48 | 42-49 | 49-52 | 43-62 |
| `popOut.resize` | 25-28 | 25-30 | 27-29 | 27-32 |
| `popOut.resize.frames` | 12-19 | 13-15 | 15-28 | 16-28 |
| `popOut.widen` | 37-44 | 35-45 | 44-48 | 41-50 |
| `popOut.widen.frames` | 16-22 | 12-23 | 20-24 | 18-25 |
| `dock.toggle` | 27-33 | 28-33 | 28-35 | 32-35 |
| `dock.next` | 38-47 | 39-46 | 39-49 | 40-48 |
| `lyrics.holdLine` | 40-44 | 37-39 | 41-46 | 41-44 |
| `lyrics.holdRelease` | 36-39 | 36-37 | 37-40 | 38-39 |
| `popOut.holdLine` | 34-39 | 31-36 | 34-43 | 34-38 |
| `popOut.holdRelease` | 34-38 | 33-35 | 35-39 | 35-39 |
| `popOut.strip.holdLine` | 27-35 | 33 | 33-36 | 35-38 |
| `popOut.strip.holdRelease` | 33-37 | 33-38 | 35-39 | 37-40 |
| `list.moveSong` | 19-20 | 20 | 19-21 | 20-21 |
| `list.removeSong` | 31-37 | 32-38 | 35-41 | 38-45 |
| `service.switch` | 106-120 | 108-120 | 127-140 | 122-136 |
| `queue.remove` | 37-44 | 36-47 | 40-45 | 40-50 |

## The sound (Apple Music)

Pause, resume and skipping should change what you hear within 50 ms too (#679). The interaction
probe above sees only the screen, and the sample library plays nothing, so the sound has its own
tool:

```sh
scripts/sound-latency.sh               # Wax is running and playing an Apple Music playlist
scripts/sound-latency.sh --rounds 12 --only next,previous
```

It presses Space (pause, then resume), ⇧⌘→ and ⇧⌘← in the running Wax, 6 rounds by default, and
listens to the Mac's audio output through a Core Audio process tap. It times each press to the
first silent output cycle (pause), the first sound again (resume), and for a skip the first sound
after the old song went quiet. The tap hears the output before volume and mute, so the Mac can stay
muted. The first run asks for System Audio Recording permission for the terminal that runs it. The
tool is a script for your Mac only: the app itself never listens to audio
(`scripts/eq-mic-permission-audit.sh`). A song that begins with silence adds that silence to a
skip's time, so look at the fastest time next to the median.

### Measured

Release builds, Mac mini M4, built-in speakers, macOS 27, 8 rounds through Wax, Liked Songs
playing. Median, fastest and slowest, in ms:

| Press | Before (0.8.68) | After (this change) | MusicKit alone |
|---|---|---|---|
| Space, pause | 75 (72-108) | 74 (71-89) | 51-74 |
| Space, resume | 245 (243-248) | 249 (245-255) | 232-256 |
| ⇧⌘→, next | 204 (192-213) | 212 (199-217) | 206-223 |
| ⇧⌘←, previous | 445 (416-477) | 440 (410-465) | 455-545 |

"MusicKit alone" sends `ApplicationMusicPlayer`'s own commands from a test, with no Wax in
between. Wax sends a skip to the player in the same millisecond as the press, and a Space press
15-20 ms after it (the log's `sound` lines give both times), so nearly all of it is Apple's player:

- MusicKit doesn't play the sound in Wax's process. It hands it to a macOS service
  (`RemotePlayerService`), and the times above are that service's, whatever the app does. Keeping
  the speakers running with silence, pausing through the playback rate instead of `pause()`, and
  jumping to the next queue entry directly instead of skipping changed none of them.
- MusicKit has no way to load a song's audio ahead. Its queue already holds the songs around the
  current one, and next was as slow 25 s into a song as right after it started.
- Previous is slower than next with the same songs, also with MusicKit alone.

So 50 ms can't be reached for resume and skips with Apple Music. What Wax does instead:

- **It shows the press at once.** Play/pause flips as you press (see `playback.toggle.key` above).
  A song, album or playlist that is started and still being looked up (the first play of Liked
  Songs took 1.45 s to sound) turns Play into a small spinner at once, until the song plays or the
  play fails. The log's `bar updated to starting` line measured it 16 ms after the press.
- **The playback log says how long the player took.** After each pause, resume, skip and new
  queue, a `sound` line says when the player's position stopped or started moving, after the
  command and after the press, for example
  `sound skipToNext: playing 95.0 ms after the command, 98.0 ms after the press`. That position is
  what the app can see; the sound follows it by about another 30-200 ms (the table's times minus
  the log's). A start that never comes is logged after 10 s.

## CI times of the newer steps

Seek, shuffle, repeat and ⌘[ have shown on CI's runner since #677; their CI times are the slower
median of two runs each (seek 27 and 41 ms, ⌘[ 59 and 79), as one run is a thin base for a 2x
check. Next and previous (shown since #687), the interactions #680 and #801 added and
`settings.shortcut` (#800) and the lyrics' hold steps got theirs the same way (#802): the slower
median of the two main runs on the morning of 2026-12-03 (06:41 and 06:58 UTC) with half again
on top, in ms. ⌥⌘P and ⌥⌘E 0.35 s after a click selected a song (#1002) got theirs the same way
from the two main runs of 2026-12-08 that started at 08:08 and 08:31 UTC (the last two rows):

| Step | Medians | `ci` |
|---|---|---|
| `playback.next` | 45, 36 | 68 |
| `playback.previous` | 34, 39 | 58 |
| `menu.playlist` | 21, 21 | 32 |
| `menu.album` | 20, 21 | 32 |
| `player.scrub` | 57, 88 | 133 |
| `player.volume` | 41, 44 | 66 |
| `page.artistFromSong` | 78, 102 | 153 |
| `queue.playNow` | 42, 54 | 81 |
| `switcher.open` | 29, 32 | 48 |
| `palette.pick` | 64, 112 | 168 |
| `palette.pin` | 25, 32 | 47 |
| `settings.colorScheme` | 259, 296 | 443 |
| `settings.language` | 296, 304 | 457 |
| `settings.shortcut` | 25, 25 | 38 |
| `lyrics.holdLine` | 47, 53 | 79 |
| `lyrics.holdRelease` | 49, 41 | 73 |
| `popOut.holdLine` | 43, 48 | 72 |
| `popOut.holdRelease` | 46, 33 | 69 |
| `popOut.strip.holdLine` | 35, 33 | 53 |
| `popOut.strip.holdRelease` | 42, 37 | 62 |
| `menu.pinAfterClick` | 56, 44 | 84 |
| `menu.enqueueAfterClick` | 21, 22 | 33 |

None of the 18 green runs of the latency job between the 2026-12-03 runs and the evening before
would have failed against their times. `player.scrub` missed one of its 8 tries in every run
there: the first, pressed where the pointer had never been. The probe now moves the pointer onto
the scrubber before each click, as a real pointer does (#936).

## What isn't measured yet

- **Apple Music's screens.** The probe runs on screenshot mode's Spotify stand-in, because CI has
  no Apple Music account; only `service.switch`, `playback.toggle.mediaKey.appleMusic` and
  `queue.remove` use its Apple Music stand-in
  (#805), a small sample library in memory. The views are the same for both services; the data
  behind them isn't.
- **What the probe can't press** (#800) is in the next section, with how each is checked instead.

To add an interaction, add a `Step` to `InteractionLatencyProbe.steps` with what to press and how
to tell it showed.

## What the probe can't press

These interactions aren't timed by `scripts/latency-test.sh`. Each says why, and what checks it
instead.

- **Dragging a song** to the sidebar to pin it, within a playlist to reorder it, or within Up next
  in Apple Music's queue (#1059). A drag is run
  by the window server with the real pointer: events the app posts to itself can't start one, and
  the probe won't move the real pointer on a Mac someone is using (or on GitHub's runner, where a
  run could move it too). What the drop does is checked instead. A reorder shows the new order
  before the service is asked
  (`PlaylistTrackReorderTests.testADroppedTrackShowsAtItsNewSpotAtOnceAndTheServiceGetsTheOrder`
  holds the service's answer back and checks the rows already moved), and so does a drop in Up
  next (`QueueMoveTests.testDraggingASongToTheTopPlaysItNext` checks the row's new place right
  after the drop, before the player moved the song). A drop on the sidebar pins
  with the same `PinnedItemsStore.pin` that ⌘↩ in the palette uses, which `palette.pin` times
  (#797).
- **A media key, Control Center or AirPods on Spotify.** macOS hands these to Spotify's player in
  its page, not to the app, and screenshot mode has no Spotify account behind it. So
  `playback.toggle.mediaKey` starts where the page has the pause: the stand-in player pauses
  itself and reports it the way Spotify's does, and the time runs until the bar shows it. How long
  Spotify's own player takes from the key to that report isn't measured. The playback log has it
  on a real account: `player state playing -> paused` when the report comes in, then
  `bar updated to paused … after the player reported it` (#651).
- **A media key on Apple Music.** It goes to MusicKit's player, which pauses by itself, so
  `playback.toggle.mediaKey.appleMusic` starts where MusicKit has paused: the stand-in pauses
  itself and sends the change notice, and the time runs until the bar shows it (#1259). How long
  MusicKit takes from the key to its notice isn't measured.
- **Double-clicking a song in the queue.** The double-click runs the same action as Play Now in
  the row's menu, so `queue.playNow` times it, without the moment macOS takes to tell a
  double-click from a single one. Since #1218 the queue watches its list's mouse-downs for the
  double-click, as the playlist does, instead of a double-click gesture on each row, which held
  every single click back for that moment (`QueuePanelTests.testADoubleClickPlaysTheRow`).

Changing a shortcut in Settings is timed (`settings.shortcut`): the probe clicks Refresh's field on
the Keyboard page (untimed), presses ⌃⌥⇧J, waits for the field to show it, and puts ⌘R back after
each try. The run's settings file is screenshot mode's own, never the one Wax uses.
