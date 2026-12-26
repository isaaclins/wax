import Foundation
import SwiftUI
import XCTest

@testable import Spotiglass

/// Guards the boundary between the test suite and the real user's preferences.
///
/// The test bundle is hosted in the app, so it inherits the bundle identifier
/// `com.isaaclins.spotiglass`. `UserDefaults.standard` inside a test therefore
/// resolves to the same persistent domain the shipping app reads at launch.
/// A test that wrote `spotify.clientID` overwrote the real stored Spotify client
/// ID with `"test-client"` and signed the user out of the actual app.
///
/// Two layers of protection live here. The behavioral tests exercise the exact
/// paths that used to clobber the real domain and assert it did not move. The
/// structural tests scan the test sources, because the leak was caused by
/// default arguments (`SpotifyAuthSettings(defaults: .standard)` and
/// `PlaybackSessionViewModel(defaults: .standard)`) that made an omission at a
/// call site invisible. They default to `AppMetadata.appDefaults` now (#1476). A sentinel check only catches paths a test happens to
/// exercise, so the structural scan is what keeps new call sites honest.
final class RealUserDefaultsIsolationTests: XCTestCase {
    // Each behavioral test writes a value made up for this run through the code under test and
    // checks that exactly that value is not in the real domain. The tests used to snapshot the real
    // domain before and after and compare the two, so any other Wax process on the same Mac (a
    // Release build running its speed tests, the app itself) that saved a setting in between failed
    // them, though the test's own writes went to the test suite (#905). No other process can write
    // a value made up during this run, so the marker catches every leak and nothing else.

    /// A string no person or other process sets, made up for this run.
    private func uniqueStringMarker() -> String { "isolation-probe-\(UUID().uuidString)" }

    /// A volume no person or other process sets: a random value with full double precision.
    private func uniqueVolumeMarker() -> Double { Double.random(in: 0.2..<0.8) }

    /// Runs `work`, which writes `markers` through the code under test, and returns the keys whose
    /// marker reached `domain` (the real preferences domain, or a stand-in for it).
    ///
    /// A leaked key gets back the value it held before `work`, so a failing run doesn't leave a
    /// made-up client ID or volume in the real settings of the Mac it ran on.
    private func keysLeaked(
        into domain: UserDefaults,
        markers: [String: Any],
        during work: () async -> Void
    ) async -> [String] {
        let previous = markers.keys.reduce(into: [String: Any]()) { $0[$1] = domain.object(forKey: $1) }
        await work()
        let leaked = markers.compactMap { key, marker -> String? in
            guard let stored = domain.object(forKey: key) else { return nil }
            return (stored as AnyObject).isEqual(marker) ? key : nil
        }.sorted()
        for key in leaked {
            if let value = previous[key] {
                domain.set(value, forKey: key)
            } else {
                domain.removeObject(forKey: key)
            }
        }
        return leaked
    }

    // MARK: - Behavioral guards

    @MainActor
    func testAuthClientIDWritesDoNotReachTheRealDomain() async {
        let marker = uniqueStringMarker()
        let settings = SpotifyAuthSettings(defaults: makeEphemeralDefaults())

        let leaked = await keysLeaked(into: .standard, markers: ["spotify.clientID": marker]) {
            // The exact shape of RootViewTests and ListDetailViewsTests, the call
            // sites that overwrote the real client ID.
            let auth = AuthViewModel(
                settings: settings,
                refreshTokenStore: MemoryOnlyRefreshTokenStore(),
                initialState: .signedOut
            )
            auth.clientID = marker
        }

        XCTAssertEqual(
            settings.clientID, marker, "The client ID must have been stored somewhere for this to prove anything.")
        XCTAssertEqual(leaked, [], "Setting clientID must not touch the real preferences domain.")
    }

    @MainActor
    func testPlaybackVolumeWritesDoNotReachTheRealDomain() async {
        let marker = uniqueVolumeMarker()
        let defaults = makeEphemeralDefaults()

        let leaked = await keysLeaked(into: .standard, markers: ["spotiglass.playbackVolume": marker]) {
            let viewModel = PlaybackSessionViewModel(
                provider: SpotifyPlaybackProvider(
                    playbackAPI: MockPlaybackAPI(), webCommander: MockWebPlaybackCommander()),
                defaults: defaults
            )
            viewModel.setPlaybackVolume(marker)
        }

        XCTAssertEqual(defaults.double(forKey: "spotiglass.playbackVolume"), marker)
        XCTAssertEqual(leaked, [], "Persisting volume must not touch the real preferences domain.")
    }

    /// Replays #1476: the player bar's tests set the volume on the stand-in host, which gives its
    /// session no defaults, and the volume was saved as the real app's.
    @MainActor
    func testTheStandInHostsVolumeDoesNotReachTheRealDomain() async {
        let marker = uniqueVolumeMarker()
        let playback = SpotiglassPlaybackHost.standIn().playbackViewModel

        let leaked = await keysLeaked(into: .standard, markers: ["spotiglass.playbackVolume": marker]) {
            playback.setPlaybackVolume(marker)
        }

        XCTAssertEqual(playback.playbackVolume, marker, "The volume must have been set for this to prove anything.")
        XCTAssertEqual(leaked, [], "A session built without defaults must not save its volume under the tests.")
    }

    /// Replays #1476: the lyrics tests shift songs through the shared store, which wrote its whole
    /// list over the real app's.
    @MainActor
    func testTheSharedLyricsTimingsDoNotReachTheRealDomain() {
        let key = LyricsTimingStore.defaultsKey
        let songID = uniqueStringMarker()
        let previous = UserDefaults.standard.data(forKey: key)

        LyricsTimingStore.shared.setOffset(1_500, for: songID)
        let leaked = String(decoding: UserDefaults.standard.data(forKey: key) ?? Data(), as: UTF8.self)
            .contains(songID)
        XCTAssertEqual(
            LyricsTimingStore.shared.offsetMs(for: songID), 1_500,
            "The shift must have been kept somewhere for this to prove anything.")
        LyricsTimingStore.shared.reset(for: songID)

        // Put back what a leak changed, so a failing run leaves the real timings as they were.
        if leaked {
            if let previous {
                UserDefaults.standard.set(previous, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        XCTAssertFalse(leaked, "The shared store must keep nothing in the real domain under the test host.")
    }

    /// The same default in the sign-in's settings, which the test host's own `AuthViewModel` uses.
    func testAuthSettingsMadeWithoutDefaultsDoNotReachTheRealDomain() async {
        let clientID = uniqueStringMarker()
        let scope = uniqueStringMarker()
        var settings = SpotifyAuthSettings()

        let leaked = await keysLeaked(
            into: .standard, markers: ["spotify.clientID": clientID, "spotify.grantedScope": scope]
        ) {
            settings.clientID = clientID
            settings.grantedScope = scope
        }

        XCTAssertEqual(settings.clientID, clientID)
        XCTAssertEqual(settings.grantedScope, scope)
        settings.grantedScope = nil
        XCTAssertNil(settings.grantedScope)
        XCTAssertEqual(leaked, [], "Settings made without defaults must stay in memory under the tests.")
    }

    /// Hosts `probe`, waits for the marker its view writes through `@AppStorage` to land, and
    /// returns the keys whose marker reached `domain`.
    ///
    /// The view writes when SwiftUI delivers its `onAppear`, however late that is on a busy Mac,
    /// so this waits for the marker itself and not for a number of passes (#1348). A leaked marker
    /// ends the wait too: it never arrives in the test store.
    @MainActor
    private func keysLeakedByHosting(_ probe: some View, marker: String, into domain: UserDefaults) async -> [String] {
        await keysLeaked(into: domain, markers: [AppStorageProbe.key: marker]) {
            ViewTestHost.host(probe)
            let landed = await AppKitTestSupport.settle(until: {
                [ViewTestHost.appStorageDefaults, domain].contains {
                    $0.string(forKey: AppStorageProbe.key) == marker
                }
            })
            XCTAssertTrue(landed, "The hosted view never wrote its marker.")
        }
    }

    @MainActor
    func testHostedAppStorageWritesDoNotReachTheRealDomain() async {
        defer { ViewTestHost.tearDownAll() }
        let marker = uniqueStringMarker()

        let leaked = await keysLeakedByHosting(AppStorageProbe(marker: marker), marker: marker, into: .standard)

        XCTAssertEqual(leaked, [], "Hosted @AppStorage must bind to the test suite, not the real domain.")
        XCTAssertEqual(
            ViewTestHost.appStorageDefaults.string(forKey: AppStorageProbe.key), marker,
            "The hosted view must have written through @AppStorage for this to prove anything.")
    }

    /// Replays #1348: the view writes its marker many turns of the main queue after it was hosted,
    /// as on a busy Mac. The check used to look after three.
    @MainActor
    func testAHostedAppStorageWriteThatComesLateIsWaitedFor() async {
        defer { ViewTestHost.tearDownAll() }
        let marker = uniqueStringMarker()

        let leaked = await keysLeakedByHosting(
            AppStorageProbe(marker: marker, turnsBeforeWriting: 50), marker: marker, into: .standard)

        XCTAssertEqual(leaked, [])
        XCTAssertEqual(ViewTestHost.appStorageDefaults.string(forKey: AppStorageProbe.key), marker)
    }

    /// A hosted view bound to the real domain, on time or late, is still caught.
    @MainActor
    func testAHostedAppStorageWriteIntoTheRealDomainIsCaught() async {
        defer { ViewTestHost.tearDownAll() }
        for turns in [0, 50] {
            // Stands in for the real domain, which a test may not write.
            let realDomain = makeEphemeralDefaults()
            let marker = uniqueStringMarker()

            let leaked = await keysLeakedByHosting(
                AppStorageProbe(marker: marker, turnsBeforeWriting: turns).defaultAppStorage(realDomain),
                marker: marker, into: realDomain)

            XCTAssertEqual(leaked, [AppStorageProbe.key], "written after \(turns) turns")
        }
    }

    /// Replays #1281: a session test built with the default (shared) pending edits records an
    /// album removal that waits for Music, then Music switches accounts and Apple Music is removed.
    /// The shared store kept that removal in, and then deleted, the real app's own list of
    /// removals still waiting for Music.
    @MainActor
    func testASessionTestDoesNotTouchTheAppsKeptAlbumRemovals() async {
        let key = AppleMusicPendingLibraryEdits.albumRemovalsDefaultsKey
        let albumID = uniqueStringMarker()
        let previous = UserDefaults.standard.object(forKey: key)
        var keptForReal = false
        var stillThereAfterSignOut = true

        let authorization = AccountMusicAuthorization()
        authorization.account = "account-a"
        let session = AppleMusicSession(authorization: authorization)
        await session.refresh()
        AppleMusicPendingLibraryEdits.shared.recordAlbumAwaitingRemoval(
            AlbumAwaitingRemoval(
                albumID: albumID, songs: [.persistentID("000000000000000A")], keys: [["31"]], at: Date()))
        keptForReal = String(decoding: UserDefaults.standard.data(forKey: key) ?? Data(), as: UTF8.self)
            .contains(albumID)
        XCTAssertTrue(
            AppleMusicPendingLibraryEdits.shared.isAlbumRemovalAwaitingMusic(albumID),
            "The removal must have been recorded for this to prove anything.")
        authorization.account = "account-b"
        await session.refresh()
        session.forgetAccount()
        if previous != nil { stillThereAfterSignOut = UserDefaults.standard.object(forKey: key) != nil }

        // Put back what a leak changed, so a failing run leaves the real removals as they were.
        if keptForReal || !stillThereAfterSignOut {
            if let previous {
                UserDefaults.standard.set(previous, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        XCTAssertFalse(keptForReal, "The shared store must keep nothing in the real domain under the test host.")
        XCTAssertTrue(stillThereAfterSignOut, "Signing out in a test must not delete the real app's removals.")
        XCTAssertNil(AppleMusicPendingLibraryEdits.sharedDefaults(runningUnitTests: true))
        XCTAssertTrue(AppleMusicPendingLibraryEdits.sharedDefaults(runningUnitTests: false) === UserDefaults.standard)
    }

    /// Replays #1473: two checkouts ran their tests at once, and the order one stored for account
    /// "u" replaced the one the other was checking, since both kept it in the real domain.
    @MainActor
    func testAnotherTestRunsLibraryOrderIsNeitherSeenNorChanged() {
        let userID = uniqueStringMarker()
        let key = LibraryRowOrderStore.key(forUserID: userID)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let mine = ["pinned:playlist:p2", LibrarySidebarOrder.homeToken]
        let theirs = ["pinned:track:one", LibrarySidebarOrder.homeToken]

        LibraryRowOrderStore.save(mine, userID: userID)
        XCTAssertNil(UserDefaults.standard.object(forKey: key), "This run's order reached the real domain.")
        UserDefaults.standard.set(theirs, forKey: key)  // the other checkout's run

        XCTAssertEqual(LibraryRowOrderStore.load(userID: userID), mine, "The other run's order was read.")
        LibraryRowOrderStore.save([], userID: userID)
        XCTAssertEqual(UserDefaults.standard.stringArray(forKey: key), theirs, "The other run's order was changed.")
    }

    /// A hosted view that writes `marker` through `@AppStorage` once it appears, or
    /// `turnsBeforeWriting` turns of the main queue later.
    private struct AppStorageProbe: View {
        static let key = "wax.tests.appStorageIsolationProbe"
        let marker: String
        var turnsBeforeWriting = 0
        @AppStorage(Self.key) private var stored = ""

        var body: some View {
            Text("probe").onAppear { write(after: turnsBeforeWriting) }
        }

        private func write(after turns: Int) {
            guard turns > 0 else {
                stored = marker
                return
            }
            DispatchQueue.main.async { write(after: turns - 1) }
        }
    }

    /// Replays #905: another Wax on the same Mac saves the volume into the real domain while the
    /// test runs. The check must not blame the test for that, and must still catch a real leak.
    func testAnotherProcessSavingASettingIsNotMistakenForALeak() async {
        // Stands in for the real domain, which a test may not write.
        let realDomain = makeEphemeralDefaults()
        realDomain.set(0.4, forKey: "spotiglass.playbackVolume")
        let testDefaults = makeEphemeralDefaults()
        let marker = uniqueVolumeMarker()

        let leakedWhileAnotherWaxSaved = await keysLeaked(
            into: realDomain, markers: ["spotiglass.playbackVolume": marker]
        ) {
            testDefaults.set(marker, forKey: "spotiglass.playbackVolume")
            realDomain.set(0.9, forKey: "spotiglass.playbackVolume")  // the other Wax
        }
        XCTAssertEqual(leakedWhileAnotherWaxSaved, [], "Another process's write is not the test's leak.")

        let leakedForReal = await keysLeaked(into: realDomain, markers: ["spotiglass.playbackVolume": marker]) {
            realDomain.set(marker, forKey: "spotiglass.playbackVolume")  // the bug this file guards against
        }
        XCTAssertEqual(leakedForReal, ["spotiglass.playbackVolume"], "A write of the test's own value must still fail.")
        XCTAssertEqual(
            realDomain.double(forKey: "spotiglass.playbackVolume"), 0.9,
            "A leak must not leave the test's value in the real settings.")

        let clientMarker = uniqueStringMarker()
        let leakedClientID = await keysLeaked(into: realDomain, markers: ["spotify.clientID": clientMarker]) {
            realDomain.set(clientMarker, forKey: "spotify.clientID")
        }
        XCTAssertEqual(leakedClientID, ["spotify.clientID"])
        XCTAssertNil(realDomain.object(forKey: "spotify.clientID"), "A key that wasn't there before goes away again.")
    }

    // MARK: - Structural guards

    private func testSourceFiles() throws -> [(name: String, contents: String)] {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let urls = try FileManager.default.subpathsOfDirectory(atPath: directory.path)
            .filter { $0.hasSuffix(".swift") }
            .map { directory.appendingPathComponent($0) }
        return try urls.map {
            (
                name: $0.lastPathComponent,
                contents: strippingWholeLineComments(try String(contentsOf: $0, encoding: .utf8))
            )
        }
    }

    /// Blanks out lines that are entirely comment, so prose describing the leak
    /// (including the doc comments in this file and in `ViewTestHost`) is not
    /// mistaken for a call site. Lines holding code are left untouched, so a URL
    /// containing `//` can never mask a real reference.
    private func strippingWholeLineComments(_ source: String) -> String {
        source
            .components(separatedBy: .newlines)
            .map { line -> String in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                let isComment = trimmed.hasPrefix("//") || trimmed.hasPrefix("*") || trimmed.hasPrefix("/*")
                return isComment ? "" : line
            }
            .joined(separator: "\n")
    }

    /// The app's yes/no flags left `@AppStorage` (#473). Under the test host they stay in memory
    /// only because each is made with `StoredFlag.app(key:defaultValue:)`; one made with
    /// `StoredFlag(key:defaultValue:defaults: .standard)` would let a test that opens the queue
    /// open it in the real app's next launch.
    func testEveryAppFlagIsMadeTheWayThatSkipsTheRealDomainUnderTests() throws {
        let appDirectory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Spotiglass")
        let paths = try FileManager.default.subpathsOfDirectory(atPath: appDirectory.path)
            .filter { $0.hasSuffix(".swift") && !$0.hasSuffix("StoredFlag.swift") }
        var offenders: [String] = []
        for path in paths {
            let source = strippingWholeLineComments(
                try String(contentsOf: appDirectory.appendingPathComponent(path), encoding: .utf8)
            )
            for (index, line) in source.components(separatedBy: .newlines).enumerated()
            where line.contains("StoredFlag(") || line.contains("@AppStorage") {
                offenders.append("\(path):\(index + 1)")
            }
        }
        // No `@AppStorage` either: it re-runs its view on every write to the defaults, and AppKit
        // writes the window frame there on each resize step, which made window managers wait (#473).
        XCTAssertTrue(
            offenders.isEmpty,
            "Make app flags with StoredFlag.app(key:defaultValue:), not StoredFlag(...) or @AppStorage: "
                + offenders.joined(separator: ", ")
        )
    }

    /// A store whose defaults fall back to `.standard` writes the real preferences from every test
    /// that doesn't pass its own, and no scan of the tests can see it (#1476).
    func testNoAppStoreFallsBackToStandardUserDefaults() throws {
        let appDirectory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Spotiglass")
        var offenders: [String] = []
        for path in try FileManager.default.subpathsOfDirectory(atPath: appDirectory.path)
        // The Library order gets the same treatment in #1473.
        where path.hasSuffix(".swift") && !path.hasSuffix("LibraryRowOrderStore.swift") {
            let source = strippingWholeLineComments(
                try String(contentsOf: appDirectory.appendingPathComponent(path), encoding: .utf8)
            )
            for (index, line) in source.components(separatedBy: .newlines).enumerated()
            where line.range(of: #"UserDefaults\??\s*=\s*(UserDefaults)?\.standard"#, options: .regularExpression)
                != nil
            {
                offenders.append("\(path):\(index + 1)")
            }
        }
        XCTAssertTrue(
            offenders.isEmpty,
            "Default to AppMetadata.appDefaults, which is nil under the tests, not to .standard: "
                + offenders.joined(separator: ", ")
        )
    }

    /// No test may reach `UserDefaults.standard`. Use `makeEphemeralDefaults()`.
    func testNoTestSourceTouchesStandardUserDefaults() throws {
        let allowed: Set<String> = [
            // This file reads the real domain deliberately, to prove it stays put. It only writes
            // keys made up for one run, which it removes again, and keys a leak overwrote, to put
            // them back.
            "RealUserDefaultsIsolationTests.swift"
        ]
        var offenders: [String] = []
        for file in try testSourceFiles() where !allowed.contains(file.name) {
            for (index, line) in file.contents.components(separatedBy: .newlines).enumerated()
            where line.contains("UserDefaults.standard") {
                offenders.append("\(file.name):\(index + 1)")
            }
        }
        XCTAssertTrue(
            offenders.isEmpty,
            "These tests reach the real preferences domain. Inject makeEphemeralDefaults() instead: "
                + offenders.joined(separator: ", ")
        )
    }

    /// Replays #635: every test's settings file stayed in `~/Library/Preferences`, about 200,000 of
    /// them, because clearing a suite's keys doesn't delete its file.
    func testThrowawayDefaultsLeaveNoFileBehind() throws {
        let suite = EphemeralDefaultsSuite()
        suite.defaults.set("value", forKey: "key")
        // Writes the file now instead of whenever macOS gets to it.
        suite.defaults.synchronize()

        let preferences = try XCTUnwrap(FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first)
            .appendingPathComponent("Preferences", isDirectory: true)
        // Where macOS keeps a suite: at its own path, or in Preferences when it only has a name.
        let file = URL(fileURLWithPath: suite.name, relativeTo: preferences).appendingPathExtension("plist")
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: file.path),
            "The settings must have been saved to \(file.path) for this to prove anything.")
        XCTAssertFalse(file.path.hasPrefix(preferences.path), "A test's settings must stay out of Preferences.")

        suite.remove()
        suite.defaults.synchronize()

        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "The file must go, not only its keys.")
    }

    /// Only the shared helper may make a suite: one made by hand leaves its file behind (#635).
    func testNoTestSourceMakesItsOwnDefaultsSuite() throws {
        var offenders: [String] = []
        for file in try testSourceFiles() where file.name != "EphemeralUserDefaults.swift" {
            for (index, line) in file.contents.components(separatedBy: .newlines).enumerated()
            // Split so this line doesn't find itself.
            where line.contains("suite" + "Name:") {
                offenders.append("\(file.name):\(index + 1)")
            }
        }
        XCTAssertTrue(
            offenders.isEmpty,
            "These tests leave a settings file behind. Use makeEphemeralDefaults() instead: "
                + offenders.joined(separator: ", ")
        )
    }

    /// Every `AuthViewModel` built in a test must inject its settings, because the
    /// initializer defaults to `SpotifyAuthSettings()`, which is in memory only under the tests
    /// but was `.standard` once: a test says where its client ID goes.
    func testEveryAuthViewModelConstructionInjectsSettings() throws {
        var offenders: [String] = []
        for file in try testSourceFiles() {
            for (line, argumentList) in constructions(of: "AuthViewModel", in: file.contents)
            where !argumentList.contains("settings:") {
                offenders.append("\(file.name):\(line)")
            }
        }
        XCTAssertTrue(
            offenders.isEmpty,
            "These AuthViewModel constructions don't say where their client ID is stored. "
                + "Pass settings: SpotifyAuthSettings(defaults: makeEphemeralDefaults()): "
                + offenders.joined(separator: ", ")
        )
    }

    /// Returns the argument list of every `type(` construction, paren balanced so
    /// multi-line call sites are read whole.
    private func constructions(of type: String, in source: String) -> [(line: Int, arguments: String)] {
        let characters = Array(source)
        let token = Array("\(type)(")
        var results: [(Int, String)] = []
        var index = 0
        var line = 1

        while index < characters.count {
            if characters[index] == "\n" { line += 1 }
            guard index + token.count <= characters.count,
                Array(characters[index..<index + token.count]) == token
            else {
                index += 1
                continue
            }
            // Reject suffix matches such as `MockAuthViewModel(`.
            if index > 0, characters[index - 1].isLetter || characters[index - 1] == "_" {
                index += 1
                continue
            }

            var depth = 0
            var cursor = index + token.count - 1
            var arguments = ""
            while cursor < characters.count {
                let character = characters[cursor]
                if character == "(" { depth += 1 }
                if character == ")" {
                    depth -= 1
                    if depth == 0 { break }
                }
                if depth >= 1 { arguments.append(character) }
                cursor += 1
            }
            results.append((line, arguments))
            index += token.count
        }
        return results
    }
}
