# CI and releases

> **As of v0.2.0, real releases are cut locally** via `./scripts/sparkle-release.sh`,
> not from CI. The script signs the nested
> privileged helper and every shipped bundle with the maintainer's Developer ID
> Application identity, submits the app
> and disk image for notarization, and staples Apple's tickets. CI has neither the
> signing identity nor the notary profile, so a CI-published Sparkle update would
> fail Gatekeeper. The workflow only produces a preview artifact.

## Continuous integration

The workflow **CI** lives at [.github/workflows/ci.yml](../.github/workflows/ci.yml) and is what actually guards `main`. The Spotiglass scheme builds the `SpotiglassEQPrivilegedHelper` target as part of the app build, while signed release packaging signs that nested helper before sealing the app.

| Aspect | Detail |
|--------|--------|
| Trigger | Every pull request, every push to `main`, and by hand (`gh workflow run ci.yml --ref <branch>`) |
| macOS jobs on pull requests | `test`, `latency-probe` and `release-test-bundle` are skipped on pull requests from this repo: the full tests run on my own Mac before merge instead (see below). Fork pull requests run them right away. |
| `static-checks` job | `ubuntu-latest`: microphone / process-tap audit, then the four-part localization audit |
| `format` job | `ubuntu-24.04` with the `swift-format` of the `swift:6.4.3-noble` image (pinned by digest, kept in the Actions cache under that digest so the image is only pulled after a bump): `make lint`, so a pull request that adds a format violation fails |
| `test` job | `xcode-27`, Xcode 27.3.0: resolve packages, full unit test suite with coverage, per-file coverage gate |
| `latency-probe` job | `xcode-27`, Xcode 27.3.0: times every interaction in a Release build and fails when one gets clearly slower than its time on that runner or stops showing ([latency.md](latency.md)). Skipped on a push to `main` that only records a release (see `release-check`) |
| `release-test-bundle` job | `xcode-27`, Xcode 27.3.0: builds the Release test bundle `make test-speed` runs, which can fail to link while the Debug one is fine (#782). Runs next to the probe and is skipped with it |
| `latency` job | `ubuntu-latest`: "Interaction latency (Release)", the one result for the two jobs above. Green only when both passed |
| `release-check` job | `ubuntu-latest`, pushes to `main` only: `scripts/ci_release_only.py` compares the push with the commit before it. When the push changes nothing but `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in project.pbxproj, `CHANGELOG.md`, `docs/appcast.xml` and a `docs/release-notes/vX.Y.Z.md`, and the CI run on the commit before the push passed its `latency` job, this push's `latency` job is skipped: that run already timed the same code (#1264). A run on main that was cancelled while it waited (a newer push arrived) or whose latency job failed doesn't count, so the release run times the code itself. The commit title is never read, and a new branch, a force push or any other file means the full run |
| On failure | The `.xcresult` bundle is uploaded as an artifact for 14 days; the latency job always uploads its report |
| Concurrency | Superseded runs are cancelled per branch, except on `main` |

The static audits run on Linux so an obvious violation fails in about a minute instead of waiting on a macOS runner. macOS runners are few and shared with my other projects, and a pull request gets several pushes while it is reviewed: in November 2026 the macOS jobs waited about 50 minutes in the queue for 11 minutes of work, and about half the runs were cancelled by the next push before they finished. So a pull request from this repo gets the Linux audits on every push and no macOS jobs on GitHub; a macOS job skipped on a pull request counts as passed for the required checks. Since mid-December 2026 the full tests of such a pull request (unit tests with the coverage gate and the latency probe) run on my own Mac instead, once per head commit, on the head merged with `main`'s tip, and the pull request merges only when they pass. They build with the same Xcode version as CI, which `scripts/ci-xcode.sh` finds from the version in `ci.yml`; when that version isn't installed they fail instead of using another one, because a newer compiler accepted code that then broke `main` on GitHub ([#1480](https://github.com/isaaclins/wax/issues/1480)). Nothing starts `ci.yml` by hand for a pull request any more. Every push to `main` runs everything on GitHub's runner, as a second look. A pull request from a fork runs the macOS jobs right away. The macOS jobs run on the `xcode-27` runner, which has macOS 27 and the Xcode my own Mac builds with. No tests run on macOS 26, the oldest version Wax supports.

CI does **not** publish a release. It has no access to the Developer ID identity
or the notary profile, and no workflow reads the Sparkle private key (the
`SPARKLE_EDDSA_PRIVATE_KEY` secret is only a backup, see the one-time setup below),
so releases stay local.

> Before this workflow existed, nothing ran the suite automatically and two tests rotted unnoticed on `main` ([#73](https://github.com/isaaclins/spotiglass/issues/73), [#74](https://github.com/isaaclins/spotiglass/issues/74)). Both were found by hand.

## Workflow

The workflow **Release artifact** lives at [.github/workflows/release-artifact.yml](../.github/workflows/release-artifact.yml).

| Aspect | Detail |
|--------|--------|
| Trigger | `workflow_dispatch` only, not on push or pull request |
| Inputs | `marketing_version` (required), `build_number` (optional; defaults to run number) |
| Steps | Resolve packages → unit tests → coverage gate → unsigned Release build → Actions artifact (preview only) |
| Artifact name | `Spotiglass-release-app` (14-day retention) |
| Permanent updates | None; cut releases locally via `scripts/sparkle-release.sh` |

Download the short-lived Actions artifact from the workflow run **Summary** page to preview a branch. For end users and Sparkle, use **GitHub Releases** (published by the local script) and the Pages-hosted appcast.

## Sparkle auto-update (serverless)

No Wax server is required. Updates use:

| Piece | Host |
|-------|------|
| Appcast RSS | [GitHub Pages](https://isaaclins.com/spotiglass/appcast.xml), from `docs/appcast.xml` on branch `main` |
| Update `.zip` | [GitHub Releases](https://github.com/isaaclins/spotiglass/releases), used by Sparkle |
| Installer `.dmg` | [GitHub Releases](https://github.com/isaaclins/spotiglass/releases), human download, drag-to-Applications |
| Archive signatures | Sparkle EdDSA (`SUPublicEDKey` in the app; private key stored locally and never committed) |
| Gatekeeper trust | Developer ID Application, hardened runtime, Apple notarization ticket stapled to the app and disk image |

The app checks the feed by itself every 4 hours (`SUScheduledCheckInterval` = 14400), or right away via **Wax → Check for Updates…** in the menu bar. Automatic **install** is on by default (`SUAutomaticallyUpdate` = true): a new version downloads in the background and installs the next time the app quits, without asking. Turning off **Settings → Account → Install updates automatically** makes it ask before installing instead.

### One-time setup (maintainer)

1. **EdDSA keys** (once per Mac / org):
   - Download [Sparkle 2.10.1](https://github.com/sparkle-project/Sparkle/releases/download/2.10.1/Sparkle-2.10.1.tar.xz) or use SPM artifacts under `build/DerivedData/SourcePackages/artifacts/sparkle/`.
   - Run `bin/generate_keys` and confirm `SUPublicEDKey` in [Spotiglass/App/SparkleInfo.plist](../Spotiglass/App/SparkleInfo.plist) matches the printed public key.
   - Export the private key: `bin/generate_keys -x scripts/sparkle_eddsa_private.key` (do **not** commit this file).
2. **Backup of the update key**: store the **full contents** of `sparkle_eddsa_private.key` as the repository Actions secret `SPARKLE_EDDSA_PRIVATE_KEY`. No workflow reads it, since releases are signed locally. It is the off-machine backup of the key: every installed copy trusts only the matching `SUPublicEDKey`, so losing the private key means no existing install can ever be updated again. Keep the secret, and update it if the key is ever rotated. GitHub never shows a secret's value again, so keep another copy (for example in a password manager) to restore from.
3. **GitHub Pages**: repo **Settings → Pages → Build from branch `main` / folder `/docs`**. The feed URL must be `https://isaaclins.com/spotiglass/appcast.xml` (matches `SUFeedURL`).

> **`SUFeedURL` must be the final HTTPS URL, never a redirecting alias.** `isaaclins.github.io`
> is a Pages alias for the `isaaclins.com` custom domain, and it 301s to **`http://`** because
> GitHub cannot enforce HTTPS while the domain is proxied through Cloudflare rather than pointed
> at the Pages IPs. App Transport Security cancels that plaintext hop, so Sparkle fails every
> check with "An error occurred in retrieving update information." (issue #80). Verify with:
>
> ```sh
> curl -sS -o /dev/null -w '%{num_redirects} %{http_code}\n' "$(
>   /usr/libexec/PlistBuddy -c 'Print :SUFeedURL' Spotiglass/App/SparkleInfo.plist)"
> # expect: 0 200
> ```

### Cutting a release

1. Confirm `main` is clean, pushed, and green in CI.
2. Confirm the Developer ID identity and notary profile are available:
   ```sh
   security find-identity -v -p codesigning | grep 'Developer ID Application'
   xcrun notarytool history --keychain-profile spotiglass
   ```
   If the profile is stored in a keychain other than the default one, check it with
   `xcrun notarytool history --keychain-profile <name> --keychain <path>` and pass it
   as `NOTARY_KEYCHAIN=<path>` (and `NOTARY_PROFILE=<name>` for another profile name)
   to the release script, which hands it to every `notarytool` call. Unlock that
   keychain first when running over ssh.
   Python 3.11 or newer must be installed (`brew install python`): the script builds
   the installer with dmgbuild, which it installs before the build into
   `build/dmg-tools` from the hash-pinned wheels in `scripts/dmg/requirements.txt`.
   The system Python 3.9 is too old for it.
3. Write the release notes (see [Release notes](#release-notes) below). This writes
   `docs/release-notes/v0.5.0.md` and the `CHANGELOG.md` entry, and the plain text for
   the update window to `build/release-notes.txt`.
4. Validate the version and release notes without building or writing files:
   ```sh
   SPARKLE_RELEASE_VALIDATE_ONLY=1 ./scripts/sparkle-release.sh 0.5.0 7 build/release-notes.txt
   ```
5. Run the local release:
   ```sh
   ./scripts/sparkle-release.sh 0.5.0 7 build/release-notes.txt
   ```
6. The script signs the privileged helper and
   other nested code from the inside out, notarizes and staples the app, creates
   and notarizes the disk image,
   signs the Sparkle archive with EdDSA, regenerates `docs/appcast.xml`, and bumps
   the project version last. Publish the generated zip and dmg in GitHub Release
   `v0.5.0` with `--notes-file docs/release-notes/v0.5.0.md`, then commit and push the
   appcast, release notes, `CHANGELOG.md` and version bump.

### Release notes

Every release has two readers, and `scripts/release_notes.py` writes for both from one source:

- **GitHub and `CHANGELOG.md`**: each change says what was wrong (what you would have noticed), what is
  different now, and links its issues and pull request. Changes are grouped under Fixed, New, Improved and
  Behind the scenes (tests, CI, docs, tooling). The same text is the GitHub release's description.
- **The update window in the app**: Sparkle shows the notes as plain text, so it gets one plain sentence per
  change you could notice in the app, without Markdown, numbers or links. (0.8.1 once showed
  `## Fixed and changed / - null (#392)` there.)

```sh
python3 scripts/release_notes.py gather 779 780 > build/facts.json      # merged PRs since the last tag
python3 scripts/release_notes.py prompt build/facts.json > build/prompt.txt
# give build/prompt.txt to the writer, save its JSON answer as build/writer.json
python3 scripts/release_notes.py render --facts build/facts.json --writer build/writer.json \
  --ask "claude -p" --version 0.5.0 --date "$(date +%F)" --plain-out build/release-notes.txt
```

The links come from the pull requests themselves (the issues they close or name with "Fixes", "Part of",
"Refs"), never from the writer. `render` checks the writer's answer one pull request at a time. When a change
fails a check (Markdown, `null` or numbers in the update window's text, a missing sentence, a pull request left
out), the writer gets one more try through `--ask`: the same prompt, its own answer and the exact problems.
Whatever still fails falls back to that pull request's title, still linked; every other pull request keeps its
written sentence. A change without its pull request number is matched to the only pull request nothing else
describes; when more than one is left, it counts as a failed change. With no answer at all, every pull request
gets its title and the update window a neutral line.

**No update for changes you can't notice.** `render` exits with code 3 and writes nothing when every change is
behind the scenes, or touches nothing under `Spotiglass/` or
`SpotiglassEQPrivilegedHelper/`. No release is cut then, so installed copies aren't offered an update that
changes nothing; those pull requests are listed with the next release that does change the app.

To rewrite the notes of a release that is already out, run `render` with `--history` (it replaces that
version's `CHANGELOG.md` entry and keeps its date), then
`python3 scripts/release_notes.py sync-github --since 0.8.76` to bring the GitHub releases in line with
`docs/release-notes/`.

The feed holds only the newest release, and Sparkle's update window shows only
that release's notes. So the notes the script embeds also list the last 200
versions, newest first, each under a line with just its version number
(`scripts/update_notes_history.py`, which reads them from the live feed and, the
first time, from its git history). Versions whose notes only say "Small fixes
behind the scenes." are left out, and so are the Markdown release pages of
0.8.0 and older. When older versions were cut, the list ends with a link to all
release notes on GitHub. Builds since #764 show only the versions newer
than the one installed; older builds show the whole list.

The **Release artifact** workflow remains useful for an unsigned preview build.
It does not publish an end-user release.

### Version and build-number rules

The script is the source of truth for versioning and enforces these before it builds anything:

| Rule | Why |
|------|-----|
| Marketing version must be `MAJOR.MINOR.PATCH` | The appcast URL rewrite assumes three numeric components, and the value is interpolated into a `sed` replacement |
| Build number must be a positive integer with no leading zeros | `007` would be written verbatim into `CFBundleVersion` and into delta filenames |
| Build number must be strictly greater than the one recorded in `project.pbxproj` | `CFBundleVersion` must increase or Sparkle will not offer the update |
| All build configurations must agree on `CURRENT_PROJECT_VERSION` | Disagreement means a manual edit, a bad merge, or an aborted run |
| Omitting the build number uses the recorded build plus one | Keeps the sequence contiguous |
| A release-notes path that is given must exist | A typo would otherwise ship the update without notes |
| The Sparkle tools tarball must match the SHA-256 pinned in the script for `SPARKLE_VERSION` | `generate_appcast` runs next to the signing identity and update key, so nothing from an unverified download runs |

The Sparkle tools come from `build/sparkle/Sparkle-<version>.tar.xz`, downloaded on the first run. Before the build starts, the script copies it into a private temporary directory, checks that copy against the checksum pinned in `sparkle_tarball_sha256` and extracts it there, so the tool that runs is the one that was checked and tools left over from an earlier run are never reused. The directory is removed when the script exits. A mismatch stops the release before anything from the tarball runs; delete the file and run again for a fresh download. To move to a newer Sparkle, add the official checksum of its `Sparkle-<version>.tar.xz` (the SHA-256 digest GitHub shows for the asset on the [Sparkle release page](https://github.com/sparkle-project/Sparkle/releases)) next to the existing one. Setting `GENERATE_APPCAST` to your own copy of the tool skips the download and the check.

On success the script rewrites `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `Spotiglass.xcodeproj/project.pbxproj`, so **the release commit carries the bump** and a later `make build` reports the shipped version. That write happens **last**, after the zip, dmg and appcast exist, so a failure part-way through leaves the project file untouched and the same command can simply be retried.

To check the version arguments, the release-notes path and an already downloaded Sparkle tarball without building or writing anything:

```bash
SPARKLE_RELEASE_VALIDATE_ONLY=1 ./scripts/sparkle-release.sh 0.5.0 7 docs/release-notes/v0.5.0.md
```

### Testing updates

- Install an older build, then cut a newer local release (or lower `CURRENT_PROJECT_VERSION` temporarily in Xcode for a development build).
- Clear Sparkle’s last-check time: `defaults delete com.isaaclins.spotiglass SULastCheckTime`
- Inspect **Console.app** filtered by `Sparkle` if something fails.

## Runner and deployment target

The app and test targets declare **macOS 26** as the deployment minimum. `xcodebuild test` requires the host OS to satisfy the test bundle’s deployment target. Use a GitHub runner image that matches (`xcode-27` is macOS 27), not one whose host OS is below the project minimum.

The workflows pin Xcode explicitly where needed (see the workflow files for the current action steps).

### Keeping the pins current

Every action in `.github/workflows` is pinned to a commit SHA with its version in a comment (`uses: actions/checkout@<sha> # v4.4.0`). [`.github/dependabot.yml`](../.github/dependabot.yml) checks them once a month and opens one pull request with all the bumps together. Dependabot reads the `# vX.Y.Z` comment to know which version a SHA is, so a new or edited `uses:` line keeps that form; `scripts/tests/test_ci_pins.py` fails the static audits when one doesn't.

Two pins aren't covered by Dependabot and are bumped by hand:

- **Xcode** (`xcode-version: '27.3.0'` in `ci.yml` three times and in `release-artifact.yml`). Bump it when GitHub's [Xcode 27 runner image](https://github.com/actions/runner-images/blob/main/images/macos/xcode-27-arm64-Readme.md) lists a newer Xcode and my own Xcode on the release machine has moved to it, so CI builds with what the releases are built with. When my own Xcode updates first, the old version has to stay installed next to it (`/Applications/Xcode_27.3.app`): the tests before a merge build with the pinned version and stop without it. Change every `xcode-version` and the step names that say it together, update the version in the job table above, then run the macOS jobs on the branch (`gh workflow run ci.yml --ref <branch>`) before merging, since a pull request from this repo doesn't run them on GitHub's runner by itself. Always write all three parts (`27.3.0`, not `27.3`): the action takes a shorter one as any 27.3.x, so CI would move to 27.3.1 on its own while the tests before a merge stayed behind. The pin test fails on a shorter version and when the workflows disagree.
- **The Swift image** of the `format` job (`swift:<version>-noble@sha256:<digest>`). The image carries the `swift-format` that judges `make lint`, so bump it when a new Swift release is out and `make lint` with that toolchain still passes on `main` (or the same pull request reformats what changed). Take the new tag's digest from `docker buildx imagetools inspect swift:<version>-noble`, replace tag and digest in one change, and update the version in the job table above.

## Signing and notarization

Published GitHub Releases are signed with Developer ID Application, use the
hardened runtime, and carry a stapled Apple notarization ticket. Gatekeeper must
accept both the app and the disk image without asking users to bypass security.
The release script verifies the code signature, validates the stapled app ticket,
and runs `spctl` before packaging. It notarizes and staples the disk image as a
separate distributed artifact.

The short-lived CI preview artifact remains unsigned because GitHub-hosted
runners do not have the local signing identity or notary profile. Do not publish
that artifact as an end-user release.

Sparkle EdDSA independently verifies that the downloaded zip came from the feed's
signing key. It complements Developer ID and notarization; it does not replace
either one.

## Wax rename and legacy feed

The bundle identifier, Keychain services, application-support directory and cache
directory names remain unchanged. The product is Wax.app; the Xcode project,
scheme and Swift module retain their internal names.

The feed baked into existing installations remains
`https://isaaclins.com/spotiglass/appcast.xml`. Before renaming the repository,
`python3 scripts/publish-legacy-feed.py docs/appcast.xml` publishes a copy into
`static/spotiglass/appcast.xml` in `isaaclins/isaaclins.github.io` on main. Hugo
therefore retains it across portfolio deployments. The release publisher runs
this after uploading the archives and pushing the current appcast. This copy is
independent of project Pages routing and requires no HTTP or cross-domain redirect.
Never rename the repository until the domain Pages deployment contains the copy.

The website's link previews (`og:url`, `og:image`) point at `https://isaaclins.com/wax/`,
which exists only once the repository is renamed. Rename it right after the rename
branch reaches `main` and the legacy feed copy is live, so shared links never show
a missing preview image for long.
Historical release asset URLs retain their original filenames; new archives use Wax.
