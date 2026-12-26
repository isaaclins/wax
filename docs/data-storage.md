# Data storage

Wax keeps minimal state on disk. Refresh tokens never leave the Keychain for web playback context — only short-lived access tokens are exposed to the hidden `WKWebView`.

## Local storage summary


| Item                              | Location                                                                                                                                | Cleared by                                                                                          |
| --------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------- |
| Spotify refresh token             | macOS Keychain (service `com.isaaclins.spotiglass.spotify-auth`, accessible after first unlock, this device only)                       | **Disconnect** in the app; a refresh Spotify rejects as a dead grant (`invalid_grant`, `invalid_client`, `unauthorized_client`), which also clears the account's library caches; replaced (and the library caches cleared) only once a reconnect's new grant is saved, so a cancelled or failed reconnect keeps it; `make sign-out` in a source checkout (`make clean` keeps it). Any other refresh error never clears it. Being offline or Spotify answering 429 or 5xx pauses the sign-in with the library on screen, and it tries again when the network comes back, after wake, on the next request, or when Spotify's `Retry-After` ends |
| Client ID and granted OAuth scope | `UserDefaults` for `com.isaaclins.spotiglass`                                                                                           | Granted scope cleared on Disconnect; client ID kept so the next sign-in does not require re-pasting |
| Added music services and the one on screen (`musicServices.added`, `musicServices.active`) | `UserDefaults` for `com.isaaclins.spotiglass` | Signing out of a service in Settings › Account removes it; deleting both sets them up again from the saved Spotify client ID |
| Recent searches in the command palette (`palette.recentSearches`, the last five that led to a result, shared by Spotify and Apple Music) | `UserDefaults` for `com.isaaclins.spotiglass` | **Clear** next to "Recent searches" in the palette; Disconnect keeps them. Screenshot mode keeps its own in memory only |
| User settings (keybinds + appearance + equalizer) | `~/Library/Application Support/Spotiglass/settings.json` (moved there from `~/.config/spotiglass/settings.json` on first launch; a symlink stays a symlink) | Delete the file (Wax rewrites defaults on next launch) |
| Copies of files Wax couldn't fully read | Next to the file: `settings.unreadable-<date>.json`, `pinned/<userID>.unreadable-<date>.json`. Made before Wax saves over a file with a value or row it couldn't read; Settings or the sidebar names the copy | Wax keeps the five newest per file; delete them by hand any time |
| Cached playlists / tracks         | `~/Library/Application Support/Spotiglass/SpotifyCache/` (sandbox is disabled, so this is the user-visible Application Support folder)  | Disconnect; same auth failures as above                                                             |
| Sidebar pins (per account)        | `~/Library/Application Support/Spotiglass/SpotifyCache/pinned/<userID>.json` - one JSON array per account (`userID` is the Spotify user id; Apple Music's pins use `apple-music-library`) | **Disconnect** clears the in-memory pins but preserves these per-account files. A later bind restores the same account's pins. |
| Cached Web API GET bodies        | `~/Library/Application Support/Spotiglass/SpotifyCache/get_responses/` (SHA256-named JSON; public search, artist and album-track pages - short TTL) | Public catalog responses survive **Disconnect**. Private `/v1/me` responses are not cached. |
| Artwork image blobs               | `~/Library/Caches/Spotiglass/Artwork/` (SHA256-named files); HTTP layer also uses `~/Library/Caches/Spotiglass/ArtworkURLCache/`       | Disconnect (cleared with Spotify cache); eviction trims disk blobs when the artwork folder exceeds ~50 MB                           |
| LRCLIB lyrics (per track id)        | `~/Library/Application Support/Spotiglass/LyricsCache/<trackId>.json` (resolved ``FetchedLyrics`` from LRCLIB)                        | Delete files in that folder, or remove the whole `LyricsCache` directory, to drop on-disk lyrics only (does not affect playlist cache) |
| App log                           | `~/Library/Application Support/Spotiglass/Logs/spotiglass.log` (this session) and `spotiglass.previous.log` (the one before), each with an `.earlier.log` part once it passes 32 MB, so at most four files and 128 MB. Everything Wax does goes in: every click, key, shortcut, scroll, menu pick and window change; every MusicKit call and HTTP request with its URL, time and whole error; every player change with its reason; the output device, its format and which app uses the microphone; covers; main-thread hangs with a stack sample; memory and CPU once a minute while playing. Tokens, codes, cookies and passwords are taken out. It stays on this Mac: for a bug report, **Save Copy of the Log…** in Settings → Account → Diagnostics writes one file from all four with your searches, names, song, playlist and device IDs, addresses' queries and home folder name replaced by stand-ins. Console gets the same lines marked private | Wax rotates the files at every launch; delete the folder any time |
| Web Playback SDK web data         | Non-persistent `WKWebView` data store (in-memory for that session)                                                                      | Quitting Wax                                                                                 |

### `settings.json` shape

```json
{
  "version": 1,
  "keybinds": [
    { "keystrokes": ["cmd-k"], "command": "palette.open", "when": "always" },
    { "keystrokes": ["cmd-,"], "command": "app.openSettings", "when": "always" }
  ],
  "appearance": {
    "colorScheme": "system"
  },
  "commandPalette": {
    "backdropBlur": true
  }
}
```

Hand-edits to the file are picked up live by Wax via a file-system watcher.


## Cache behavior

### Playlist and track metadata (`SpotifyCache`)

- Keyed by playlist and Spotify snapshot ID for saved tracks.
- Short TTL (five minutes by default) for treating cached tracks as still valid for instant display.
- **Stale-while-revalidate**: opening a playlist shows cached tracks immediately when the snapshot and TTL match; the app still refreshes from the Spotify Web API in the background and updates the UI when new data arrives. A manual **Refresh** from the toolbar or ⌘R (for the active playlist or detail surface), or changing the playlist snapshot, invalidates or bypasses the soft cache as before.
- **Playlist list**: on launch, if the on-disk playlist list is newer than about **30 minutes**, Wax skips an automatic `GET /v1/me/playlists` round-trip and only loads tracks for the current selection (still subject to track-cache rules above). Older lists still trigger a refresh. Use **Refresh** (⌘R) from Home or the toolbar when you need the latest sidebar immediately. With Spotify, the saved list is already in the sidebar, to look at only, while Wax renews the saved sign-in at launch. A sign-in Spotify rejects takes it off the screen and deletes it as above.
- Does not contain tokens or credentials.

### Web API GET response cache (`get_responses/`)

- In-memory plus optional on-disk JSON for **read-only public** Spotify Web API GETs that are safe to reuse briefly (e.g. search, artist metadata and album track pages). Private `/v1/me` responses are never cached. **Not** used for playlist list or playlist items (those use the snapshot-aware caches above).
- TTLs are short (on the order of **90s–15m** depending on endpoint) to reduce rate limiting while keeping results reasonably fresh.

### Artwork (CDN images)

- Loaded URLs are deduplicated in memory and stored on disk as image bytes (not JSON). Same artwork URL reuses cache across scrolling and restarts until cleared.
- Does not contain tokens or credentials.

The log (see the table above) never contains tokens, authorization codes, cookies or passwords. Everything else Wax does goes in, so attach the copy from **Save Copy of the Log…** to public reports, not the raw files. In that copy each value gets a stand-in such as `#3f2a9c1d` that is the same wherever the value shows up, so a report still shows that the same song or device came back; a new copy uses new stand-ins.

## Troubleshooting Keychain errors

If sign-in fails with a message about **Keychain**, **macOS blocked access**, or a **security error code**, try: unlock your Mac and retry; use **Disconnect** then **Connect** again; reinstall Wax from the same distribution you used before (Keychain items are tied to the app’s code signature). When reporting an issue, include the numeric **security error** code shown in the message if present.