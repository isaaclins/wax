import MusicKit
import XCTest
import os

@testable import Spotiglass

/// The two edit routes behind Apple Music library edits, with both mocked: which route each edit
/// takes, which IDs it sends, and what the browser sees before the library on this Mac catches up.
///
/// The IDs are the ones a real run against an Apple Music account produced (macOS 27): library
/// songs shown under `i.` IDs, playlist rows under the Music persistent ID as a signed decimal.
final class AppleMusicLibraryEditorTests: XCTestCase {
    private var lookup: MockLibraryLookup!
    private var cloud: MockCloudLibrary!
    private var musicApp: MockMusicApp!
    private var pending: AppleMusicPendingLibraryEdits!
    private var editor: AppleMusicLibraryEditor!

    override func setUp() {
        super.setUp()
        makeEditor()
    }

    private func makeEditor(now: @escaping @Sendable () -> Date = Date.init) {
        lookup = MockLibraryLookup()
        cloud = MockCloudLibrary()
        musicApp = MockMusicApp()
        pending = AppleMusicPendingLibraryEdits(now: now)
        editor = AppleMusicLibraryEditor(
            lookup: lookup,
            cloud: cloud,
            musicApp: musicApp,
            pending: pending,
            songReferences: AppleMusicSongReferenceRegistry()
        )
    }

    // MARK: - Liked Songs

    func testLikeSavesACatalogSongToTheLibraryAndLovesIt() async throws {
        lookup.catalogTracksByID["699902614"] = Self.track(id: "699902614", name: "Computer Love")

        try await editor.saveSongs(ids: ["699902614"])

        XCTAssertEqual(cloud.calls, ["addToLibrary(songs:699902614 albums:)", "rate(love,699902614,catalog)"])
        XCTAssertTrue(pending.isSaved(["699902614"]))
        let statuses = try await editor.songStatuses(ids: ["699902614"])
        XCTAssertEqual(statuses, [true], "the like shows before the library on this Mac has the song")
    }

    func testLikeOfASongAlreadyInTheLibraryOnlyLovesIt() async throws {
        lookup.songsByID["i.aJGomv4H36dmrrA"] = Self.librarySong(
            "i.aJGomv4H36dmrrA", catalog: "1710983273", persistent: "367911FB05FE6876")

        try await editor.saveSongs(ids: ["i.aJGomv4H36dmrrA"])

        XCTAssertEqual(cloud.calls, ["rate(love,1710983273,catalog)"])
    }

    /// #1268: an unlike only takes the love off. The song stays in the library and in every
    /// playlist, so the Music app isn't asked to delete anything.
    func testUnlikeClearsTheLoveAndLeavesTheSongInTheLibrary() async throws {
        lookup.songsByID["i.aJGomv4H36dmrrA"] = Self.librarySong(
            "i.aJGomv4H36dmrrA", catalog: "1710983273", persistent: "367911FB05FE6876")
        cloud.lovedIDs = ["1710983273"]

        try await editor.removeSongs(ids: ["i.aJGomv4H36dmrrA"])

        XCTAssertEqual(musicApp.calls, [], "nothing is deleted from the library")
        XCTAssertEqual(cloud.calls, ["rate(clear,1710983273,catalog)"])
        XCTAssertFalse(pending.isRemoved(["i.aJGomv4H36dmrrA"]), "playlists keep the song")
        let statuses = try await editor.songStatuses(ids: ["i.aJGomv4H36dmrrA"])
        XCTAssertEqual(statuses, [false], "the unlike shows before Favourite Songs catches up")
    }

    /// #1270's selection: two songs liked a minute ago and four older ones, unliked together.
    /// The one Apple Music refuses stays liked; the other five are unliked, and the error names
    /// only the one that stayed.
    func testUnlikingSeveralSongsUnlikesEveryOneThatCanBe() async throws {
        lookup.catalogTracksByID["1001"] = Self.track(id: "1001", name: "STORM I")
        lookup.catalogTracksByID["1002"] = Self.track(id: "1002", name: "STORM II")
        try await editor.saveSongs(ids: ["1001", "1002"])
        let older = ["i.older1", "i.older2", "i.older3", "i.older4"]
        for (index, id) in older.enumerated() {
            lookup.songsByID[id] = Self.librarySong(id, catalog: "200\(index)", persistent: "AB\(index)")
        }
        cloud.lovedIDs.formUnion(["2000", "2001", "2002", "2003"])
        cloud.ratingFailsFor = ["2002"]
        cloud.calls = []

        do {
            try await editor.removeSongs(ids: ["1001", "1002"] + older)
            XCTFail("one song stayed liked")
        } catch let partial as MusicLibraryPartialEditError {
            XCTAssertEqual(partial.completed, 5)
            XCTAssertEqual(partial.total, 6)
            XCTAssertEqual(partial.unchangedIDs, ["i.older3"])
        }

        XCTAssertEqual(
            cloud.calls,
            ["1001", "1002", "2000", "2001", "2003"].map { "rate(clear,\($0),catalog)" })
        XCTAssertEqual(musicApp.calls, [], "nothing is deleted from the library")
        let statuses = try await editor.songStatuses(ids: ["1001", "1002", "i.older1", "i.older3"])
        XCTAssertEqual(statuses, [false, false, false, true])
    }

    /// Every song refused: nothing changed, so the reason itself comes back, not a partial edit.
    func testAnUnlikeNoSongWentThroughThrowsTheReason() async throws {
        lookup.songsByID["i.aJGomv4H36dmrrA"] = Self.librarySong(
            "i.aJGomv4H36dmrrA", catalog: "1710983273", persistent: "367911FB05FE6876")
        cloud.ratingFailsFor = ["1710983273"]

        do {
            try await editor.removeSongs(ids: ["i.aJGomv4H36dmrrA"])
            XCTFail("the unlike failed")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .timedOut)
        }
    }

    /// Unliking seconds after a like: the love comes off by the catalog ID the like used.
    func testUnlikeRightAfterALikeClearsTheLoveItGave() async throws {
        lookup.catalogTracksByID["699902614"] = Self.track(
            id: "699902614", name: "Computer Love", artist: "Kraftwerk", album: "Computer World (Remastered)"
        )
        try await editor.saveSongs(ids: ["699902614"])

        try await editor.removeSongs(ids: ["699902614"])

        XCTAssertEqual(musicApp.calls, [])
        XCTAssertEqual(cloud.calls.last, "rate(clear,699902614,catalog)")
        XCTAssertEqual(pending.applied(toFavourites: []).map(\.id), [], "Liked Songs no longer lists it")
        let statuses = try await editor.songStatuses(ids: ["699902614"])
        XCTAssertEqual(statuses, [false])
    }

    /// Liking catalog song B while the library already has song A with the same title, artist and
    /// album: unliking B before it reaches Music must not match A. The script only takes tracks
    /// Music added since the like.
    func testUnlikeRightAfterALikeOnlyMatchesSongsAddedSinceTheLike() {
        let savedAt = Date(timeIntervalSince1970: 1_000_000)
        let script = MusicAppScripts.removeFromLibrary(
            [.metadata(name: "Computer Love", artist: "Kraftwerk", album: "Computer World", addedSince: savedAt)],
            now: savedAt.addingTimeInterval(20)
        )

        let margin = 20 + MusicAppScripts.addedSinceMarginSeconds
        XCTAssertTrue(script.hasPrefix("set scriptNow to (current date)\ntell application \"Music\""), script)
        XCTAssertTrue(script.contains("set cutoff to (scriptNow - \(margin))"), script)
        XCTAssertTrue(
            script.contains(
                #"name is "Computer Love" and artist is "Kraftwerk" and album is "Computer World" and date added is greater than cutoff"#
            ), script)
    }

    /// Unlike, then like again: the song never left the library, so the like only loves it.
    func testLikeRightAfterAnUnlikeLovesTheSongAgain() async throws {
        lookup.songsByID["i.aJGomv4H36dmrrA"] = Self.librarySong(
            "i.aJGomv4H36dmrrA", catalog: "1710983273", persistent: "367911FB05FE6876")
        try await editor.removeSongs(ids: ["i.aJGomv4H36dmrrA"])
        cloud.calls = []

        try await editor.saveSongs(ids: ["i.aJGomv4H36dmrrA"])

        XCTAssertEqual(cloud.calls, ["rate(love,1710983273,catalog)"])
        let statuses = try await editor.songStatuses(ids: ["i.aJGomv4H36dmrrA"])
        XCTAssertEqual(statuses, [true])
    }

    /// The time limit starts when the like was sent, with seconds of slack, so a song with the
    /// same details imported minutes earlier is outside it.
    func testTheRecentSongMatchStartsWhenTheLikeWasSent() async throws {
        lookup.catalogTracksByID["699902614"] = Self.track(
            id: "699902614", name: "Computer Love", album: "Computer World")
        let before = Date()
        try await editor.saveSongs(ids: ["699902614"])
        let after = Date()

        let sent = try XCTUnwrap(pending.savedSong(matching: ["699902614"])?.at)
        XCTAssertGreaterThanOrEqual(sent, before)
        XCTAssertLessThanOrEqual(sent, after)
        XCTAssertLessThanOrEqual(MusicAppScripts.addedSinceMarginSeconds, 10)
        let script = MusicAppScripts.removeFromLibrary(
            [.metadata(name: "Computer Love", artist: "Kraftwerk", album: "Computer World", addedSince: sent)],
            now: sent.addingTimeInterval(120)
        )
        XCTAssertTrue(
            script.contains("set cutoff to (scriptNow - \(120 + MusicAppScripts.addedSinceMarginSeconds))"), script)
    }

    /// #400 saw Liked Songs drop to one below the right count after liking a catalog song and
    /// unliking it again. This replays that sequence with every order in which Favourite Songs can
    /// catch up (before or after the like shows, before or after the unlike), and with the row the
    /// unlike was sent from in either shape. Every read after the unlike must show exactly the
    /// songs that were there before the like.
    func testLikeThenUnlikeAlwaysLeavesTheCountItStartedWith() async throws {
        let meta = { (name: String) in AppleMusicPendingLibraryEdits.metadataKey(name: name, artist: "Rihanna") }
        let others = [
            ("i.one", "1001", "Umbrella"), ("i.two", "1002", "Diamonds (Remix)"), ("i.three", "1003", "Stay"),
        ]
        .map { id, catalog, name in
            (track: Self.track(id: id, name: name, artist: "Rihanna"), keys: Set([id, catalog, meta(name)]))
        }
        let diamonds = (
            track: Self.track(id: "i.dia", name: "Diamonds", artist: "Rihanna"),
            keys: Set(["i.dia", "565345164", meta("Diamonds")])
        )

        for unlikeFromLibraryRow in [false, true] {
            for favouritesListTheUnlikedSong in [false, true] {
                makeEditor()
                lookup.catalogTracksByID["565345164"] = Self.track(
                    id: "565345164", name: "Diamonds", artist: "Rihanna", album: "Unapologetic"
                )
                try await editor.saveSongs(ids: ["565345164"])
                XCTAssertEqual(pending.applied(toFavourites: others).count, 4, "like, stale read")
                let rowID: String
                if unlikeFromLibraryRow {
                    XCTAssertEqual(pending.applied(toFavourites: [diamonds] + others).count, 4, "like, caught up")
                    lookup.songsByID["i.dia"] = AppleMusicSongReference(
                        itemID: "i.dia", catalogID: "565345164", cloudLibraryID: "i.dia",
                        musicAppPersistentID: "367911FB05FE6876", isInLibrary: true, title: "Diamonds",
                        artistName: "Rihanna"
                    )
                    rowID = "i.dia"
                } else {
                    rowID = "565345164"
                }

                try await editor.removeSongs(ids: [rowID])

                let read = (favouritesListTheUnlikedSong ? [diamonds] : []) + others
                let shown = pending.applied(toFavourites: read)
                XCTAssertEqual(
                    shown.map(\.id), others.map(\.track.id),
                    "row \(rowID), Favourite Songs still lists it: \(favouritesListTheUnlikedSong)")
                // A second read (Favourite Songs catching up) keeps the count.
                XCTAssertEqual(pending.applied(toFavourites: others).count, 3)
            }
        }
    }

    /// A playlist row nothing can name to Apple Music (no catalog or cloud library ID) can't be
    /// unliked; nothing is sent.
    func testUnlikeOfASongApplesAPICantNameIsRefused() async {
        await assertThrowsEditError(.notEditable) { try await self.editor.removeSongs(ids: ["-30"]) }
        XCTAssertEqual(cloud.calls, [])
        XCTAssertEqual(musicApp.calls, [])
    }

    /// The love is the like now: when it fails, the like fails, though the save went out first.
    func testAFailedLoveFailsTheLike() async throws {
        cloud.ratingError = AppleMusicLibraryEditError.requestFailed
        await assertThrowsEditError(.requestFailed) { try await self.editor.saveSongs(ids: ["699902614"]) }
        XCTAssertEqual(cloud.calls.first, "addToLibrary(songs:699902614 albums:)")
        XCTAssertNil(pending.isLoved(["699902614"]), "not shown as liked")
    }

    // MARK: - Liked Songs are Favourite Songs (#1268)

    /// The real library: Favourite Songs (`p.xYUMXrPzza`, no description, every song loved) and
    /// Apple's "My music mix" (`p.YJXV7dEIe7gZkkd`, a description, none loved) are the read-only
    /// playlists. Liked Songs lists Favourite Songs, and remembers where it found it.
    func testLikedSongsAreTheReadOnlyPlaylistWhoseSongsAreAllLoved() async throws {
        cloud.readOnlyIDs = ["p.YJXV7dEIe7gZkkd", "p.xYUMXrPzza"]
        cloud.songsByPlaylist["p.YJXV7dEIe7gZkkd"] = [
            try AppleMusicFixtures.song(id: "a.1487502476", title: "everything i wanted")
        ]
        cloud.songsByPlaylist["p.xYUMXrPzza"] = [
            try AppleMusicFixtures.song(id: "i.7PJNXv2f0Z6aYYv", title: "Meu Carro Não Tem Porta Luva"),
            try AppleMusicFixtures.song(id: "i.NJv8KLQHldKbYYR", title: "DOMINGO DE BOTE"),
        ]
        cloud.lovedIDs = ["i.7PJNXv2f0Z6aYYv", "i.NJv8KLQHldKbYYR"]

        let songs = try await editor.favouriteSongs()

        XCTAssertEqual(songs.map(\.id.rawValue), ["i.7PJNXv2f0Z6aYYv", "i.NJv8KLQHldKbYYR"])
        XCTAssertEqual(pending.knownFavouritesCloudIDs, ["p.xYUMXrPzza"])
        cloud.reads = []
        _ = try await editor.favouriteSongs()
        XCTAssertEqual(
            cloud.reads,
            ["playlistTracks(p.xYUMXrPzza)", "lovedSongIDs(library:i.7PJNXv2f0Z6aYYv,i.NJv8KLQHldKbYYR catalog:)"],
            "the next read goes straight to it")
    }

    /// Nobody liked anything yet: no read-only playlist has only loved songs, Liked Songs is empty.
    func testLikedSongsAreEmptyWithoutAFavouriteSongsPlaylist() async throws {
        cloud.readOnlyIDs = ["p.YJXV7dEIe7gZkkd", "p.empty"]
        cloud.songsByPlaylist["p.YJXV7dEIe7gZkkd"] = [try AppleMusicFixtures.song(id: "a.1", title: "Mix song")]
        cloud.songsByPlaylist["p.empty"] = []

        let songs = try await editor.favouriteSongs()

        XCTAssertEqual(songs, [])
        XCTAssertEqual(pending.knownFavouritesCloudIDs, [])
    }

    /// The remembered playlist no longer holds loved songs (another account, or unliked): it is
    /// looked for again among the others.
    func testARememberedFavouritesPlaylistThatNoLongerFitsIsLookedForAgain() async throws {
        pending.recordFavourites([AppleMusicFavouritesList(cloudID: "p.old", songs: [])])
        cloud.songsByPlaylist["p.old"] = [try AppleMusicFixtures.song(id: "i.notloved", title: "Not loved")]
        cloud.readOnlyIDs = ["p.old", "p.xYUMXrPzza"]
        cloud.songsByPlaylist["p.xYUMXrPzza"] = [try AppleMusicFixtures.song(id: "i.loved", title: "Loved")]
        cloud.lovedIDs = ["i.loved"]

        let songs = try await editor.favouriteSongs()

        XCTAssertEqual(songs.map(\.id.rawValue), ["i.loved"])
        XCTAssertEqual(pending.knownFavouritesCloudIDs, ["p.xYUMXrPzza"])
        XCTAssertEqual(cloud.reads.filter { $0 == "playlistTracks(p.old)" }.count, 1, "not read twice")
    }

    /// A smart playlist of loved songs only that holds exactly my favourites can't be told from
    /// Favourite Songs. Neither is settled on: once I favourite a song (here, in Music or on my
    /// phone) the smart playlist doesn't take, the next read finds the longer Favourite Songs.
    func testATieIsntSettledSoALaterFavouriteFindsFavouriteSongs() async throws {
        let first = [
            try AppleMusicFixtures.song(id: "i.fav0", title: "Favourite 0"),
            try AppleMusicFixtures.song(id: "i.fav1", title: "Favourite 1"),
        ]
        cloud.readOnlyIDs = ["p.smart", "p.xYUMXrPzza"]
        cloud.songsByPlaylist["p.smart"] = first
        cloud.songsByPlaylist["p.xYUMXrPzza"] = first
        cloud.lovedIDs = ["i.fav0", "i.fav1"]

        let tied = try await editor.favouriteSongs()
        XCTAssertEqual(tied.count, 2)
        XCTAssertEqual(pending.knownFavouritesCloudIDs, ["p.smart", "p.xYUMXrPzza"], "not settled on either")

        // Favourited on my phone; Favourite Songs takes it, the smart playlist doesn't.
        cloud.songsByPlaylist["p.xYUMXrPzza"] =
            first + [try AppleMusicFixtures.song(id: "i.fav2", title: "Favourite 2")]
        cloud.lovedIDs.insert("i.fav2")
        let songs = try await editor.favouriteSongs()

        XCTAssertEqual(songs.map(\.id.rawValue), ["i.fav0", "i.fav1", "i.fav2"])
        XCTAssertEqual(pending.knownFavouritesCloudIDs, ["p.xYUMXrPzza"])
    }

    /// A like goes out by the catalog song. Favourite Songs lists it at the top at once, while the
    /// library song's own rating may not say loved yet: Favourite Songs is still recognised.
    func testASongLikedMomentsAgoDoesntHideFavouriteSongs() async throws {
        lookup.catalogTracksByID["699902614"] = Self.track(
            id: "699902614", name: "Computer Love", artist: "Kraftwerk", album: "Computer World (Remastered)")
        try await editor.saveSongs(ids: ["699902614"])
        cloud.readOnlyIDs = ["p.xYUMXrPzza"]
        cloud.songsByPlaylist["p.xYUMXrPzza"] = [
            try AppleMusicFixtures.song(id: "i.computerlove", title: "Computer Love", catalogID: "699902614"),
            try AppleMusicFixtures.song(id: "i.fav1", title: "Favourite 1"),
        ]
        cloud.lovedIDs = ["i.fav1"]

        let songs = try await editor.favouriteSongs()

        XCTAssertEqual(songs.map(\.id.rawValue), ["i.computerlove", "i.fav1"])
        XCTAssertEqual(pending.knownFavouritesCloudIDs, ["p.xYUMXrPzza"])
    }

    /// A song liked from Wax is loved by its catalog ID. Long after, with the like no longer
    /// pending (here: after a relaunch), its library song may still not read as loved: the
    /// catalog song's rating counts, and Liked Songs doesn't turn empty (#1295).
    func testAnOldLikeThatOnlyTheCatalogSongShowsDoesntHideFavouriteSongs() async throws {
        try await editor.saveSongs(ids: ["699902614"])
        XCTAssertTrue(cloud.calls.contains("rate(love,699902614,catalog)"), "the like went out by catalog ID")
        cloud.lovedIDs.insert("i.fav1")
        cloud.readOnlyIDs = ["p.xYUMXrPzza"]
        cloud.songsByPlaylist["p.xYUMXrPzza"] = [
            try AppleMusicFixtures.song(id: "i.computerlove", title: "Computer Love", catalogID: "699902614"),
            try AppleMusicFixtures.song(id: "i.fav1", title: "Favourite 1", catalogID: "1001"),
        ]
        let laterPending = AppleMusicPendingLibraryEdits()
        let later = AppleMusicLibraryEditor(lookup: lookup, cloud: cloud, musicApp: musicApp, pending: laterPending)

        cloud.reads = []
        let songs = try await later.favouriteSongs()

        XCTAssertEqual(songs.map(\.id.rawValue), ["i.computerlove", "i.fav1"])
        XCTAssertEqual(laterPending.knownFavouritesCloudIDs, ["p.xYUMXrPzza"])
        XCTAssertEqual(
            cloud.reads.filter { $0.hasPrefix("lovedSongIDs") },
            [
                "lovedSongIDs(library:i.computerlove,i.fav1 catalog:)",
                "lovedSongIDs(library: catalog:699902614)",
            ],
            "only the song in doubt is asked about again")
    }

    /// Neither the library song nor its catalog song is loved: the playlist isn't Favourite Songs.
    func testASongLovedUnderNeitherIDStillRulesAPlaylistOut() async throws {
        cloud.readOnlyIDs = ["p.mix"]
        cloud.songsByPlaylist["p.mix"] = [
            try AppleMusicFixtures.song(id: "i.a", title: "Loved", catalogID: "1001"),
            try AppleMusicFixtures.song(id: "i.b", title: "Not loved", catalogID: "1002"),
        ]
        cloud.lovedIDs = ["i.a", "1001"]

        let songs = try await editor.favouriteSongs()

        XCTAssertEqual(songs, [])
        XCTAssertEqual(pending.knownFavouritesCloudIDs, [])
    }

    /// Unliking the newest favourite, then Liked Songs reads again at once (what the browser does
    /// after an unlike): Favourite Songs still lists the song though its love is gone. That is the
    /// lag, not another playlist: Liked Songs keeps the other favourites instead of turning empty.
    func testLikedSongsReadRightAfterAnUnlikeStillFindFavouriteSongs() async throws {
        lookup.songsByID["i.7PJNXv2f0Z6aYYv"] = Self.librarySong(
            "i.7PJNXv2f0Z6aYYv", catalog: "1710983273", persistent: "367911FB05FE6876")
        cloud.readOnlyIDs = ["p.xYUMXrPzza"]
        cloud.songsByPlaylist["p.xYUMXrPzza"] = [
            try AppleMusicFixtures.song(id: "i.7PJNXv2f0Z6aYYv", title: "Meu Carro Não Tem Porta Luva"),
            try AppleMusicFixtures.song(id: "i.NJv8KLQHldKbYYR", title: "DOMINGO DE BOTE"),
        ]
        cloud.lovedIDs = ["i.7PJNXv2f0Z6aYYv", "i.NJv8KLQHldKbYYR", "1710983273"]
        _ = try await editor.favouriteSongs()

        try await editor.removeSongs(ids: ["i.7PJNXv2f0Z6aYYv"])
        // Apple keeps one rating per song: the clear by catalog ID clears it under the library ID too.
        cloud.lovedIDs.remove("i.7PJNXv2f0Z6aYYv")
        let songs = try await editor.favouriteSongs()

        XCTAssertEqual(songs.map(\.id.rawValue), ["i.7PJNXv2f0Z6aYYv", "i.NJv8KLQHldKbYYR"], "still Favourite Songs")
        XCTAssertEqual(pending.knownFavouritesCloudIDs, ["p.xYUMXrPzza"])
        let shown = pending.applied(
            toFavourites: songs.map { song in
                (
                    track: Self.track(id: song.id.rawValue, name: song.title),
                    keys: AppleMusicSongIdentity(encoding: song).keys(itemID: song.id.rawValue)
                )
            })
        XCTAssertEqual(shown.map(\.id), ["i.NJv8KLQHldKbYYR"], "the unliked song is left out until it drops")
    }

    /// 250 favourites, three pages (#1291): the first 100 are handed over before the rest is read,
    /// both when Favourite Songs has to be found and when it is remembered.
    func testALongFavouriteSongsHandsOverItsFirstPageBeforeTheRestIsRead() async throws {
        cloud.readOnlyIDs = ["p.top25", "p.xYUMXrPzza"]
        let favourites = try (0..<250).map {
            try AppleMusicFixtures.song(id: "i.fav\($0)", title: "Favourite \($0)")
        }
        cloud.songsByPlaylist["p.top25"] = Array(favourites.prefix(25))
        cloud.songsByPlaylist["p.xYUMXrPzza"] = favourites
        cloud.lovedIDs = Set(favourites.map(\.id.rawValue))

        for remembered in [[], ["p.xYUMXrPzza"]] {
            XCTAssertEqual(pending.knownFavouritesCloudIDs, remembered)
            var events: [String] = []
            cloud.beforeRestOfPlaylist = { events.append("rest") }
            let songs = try await editor.favouriteSongs { first in
                XCTAssertEqual(first.map(\.id), favourites.prefix(100).map(\.id))
                events.append("first page")
            }
            XCTAssertEqual(events, ["first page", "rest"], "remembered: \(remembered)")
            XCTAssertEqual(songs.map(\.id), favourites.map(\.id))
        }
    }

    /// A long playlist that only starts with loved songs, such as a yearly Replay, doesn't keep
    /// the first page of Favourite Songs waiting: an unloved song on its own first page rules it out.
    func testALongPlaylistThatOnlyStartsWithLovedSongsDoesntHoldTheFirstPageBack() async throws {
        let favourites = try (0..<150).map {
            try AppleMusicFixtures.song(id: "i.fav\($0)", title: "Favourite \($0)")
        }
        let others = try (0..<80).map { try AppleMusicFixtures.song(id: "i.s\($0)", title: "Song \($0)") }
        cloud.readOnlyIDs = ["p.replay", "p.xYUMXrPzza"]
        cloud.songsByPlaylist["p.replay"] = Array(favourites.prefix(20)) + others
        cloud.songsByPlaylist["p.xYUMXrPzza"] = favourites
        cloud.lovedIDs = Set(favourites.map(\.id.rawValue))

        var handedOver: [[Song]] = []
        let songs = try await editor.favouriteSongs { handedOver.append($0) }

        XCTAssertEqual(handedOver.map { $0.map(\.id) }, [favourites.prefix(100).map(\.id)])
        XCTAssertEqual(songs.map(\.id), favourites.map(\.id))
    }

    /// A long read-only playlist is not handed over as Liked Songs while it may be another one: a
    /// remembered one whose songs aren't loved, one with an unloved song on its first page, or one
    /// of two whose first pages are all loved.
    func testAFirstPageThatMayNotBeFavouriteSongsIsntHandedOver() async throws {
        let songs = try (0..<150).map { try AppleMusicFixtures.song(id: "i.s\($0)", title: "Song \($0)") }
        let ids = songs.map(\.id.rawValue)

        pending.recordFavourites([AppleMusicFavouritesList(cloudID: "p.old", songs: [])])
        cloud.songsByPlaylist["p.old"] = songs
        let gone = try await editor.favouriteSongs { _ in XCTFail("handed over songs that aren't loved") }
        XCTAssertEqual(gone, [])

        cloud.readOnlyIDs = ["p.mix"]
        cloud.songsByPlaylist["p.mix"] = songs
        cloud.lovedIDs = Set(ids).subtracting(["i.s50"])
        _ = try await editor.favouriteSongs { _ in XCTFail("handed over a page with an unloved song") }

        pending.recordFavourites([])
        cloud.readOnlyIDs = ["p.smart", "p.xYUMXrPzza"]
        cloud.songsByPlaylist["p.smart"] = Array(songs.suffix(120))
        cloud.songsByPlaylist["p.xYUMXrPzza"] = songs
        cloud.lovedIDs = Set(ids)
        let found = try await editor.favouriteSongs { _ in XCTFail("handed over one of two long playlists") }
        XCTAssertEqual(found.count, 150)
    }

    /// Favourite Songs still lists a song unliked elsewhere, and a Replay's first 100 songs are all
    /// loved: the Replay's page isn't shown first, only to be replaced.
    func testAnotherPlaylistsLovedPageIsntHandedOverWhileFavouriteSongsIsBehind() async throws {
        let favourites = try (0..<150).map {
            try AppleMusicFixtures.song(id: "i.fav\($0)", title: "Favourite \($0)")
        }
        cloud.readOnlyIDs = ["p.replay", "p.xYUMXrPzza"]
        cloud.songsByPlaylist["p.replay"] =
            Array(favourites.suffix(100)) + [try AppleMusicFixtures.song(id: "i.other", title: "Other")]
        cloud.songsByPlaylist["p.xYUMXrPzza"] = favourites

        for (unliked, count) in [(30, 150), (3, 0)] {
            pending.recordFavourites([])
            cloud.lovedIDs = Set(favourites.map(\.id.rawValue)).subtracting(["i.fav\(unliked)"])
            let songs = try await editor.favouriteSongs { _ in XCTFail("handed over the Replay (\(unliked))") }
            XCTAssertEqual(songs.count, count, "unliked: \(unliked)")
        }
    }

    /// The remembered Favourite Songs still shows its first page early while Apple Music catches up
    /// with an unlike made elsewhere (#1293), and its first songs' ratings are read only once.
    func testARememberedFavouriteSongsThatIsCatchingUpHandsOverItsFirstPage() async throws {
        let songs = try (0..<150).map { try AppleMusicFixtures.song(id: "i.s\($0)", title: "Song \($0)") }
        cloud.readOnlyIDs = ["p.xYUMXrPzza"]
        cloud.songsByPlaylist["p.xYUMXrPzza"] = songs
        cloud.lovedIDs = Set(songs.map(\.id.rawValue)).subtracting(["i.s3"])
        pending.recordFavourites([AppleMusicFavouritesList(cloudID: "p.xYUMXrPzza", songs: [])])

        var handedOver: [Int] = []
        let read = try await editor.favouriteSongs { handedOver.append($0.count) }

        XCTAssertEqual(handedOver, [100])
        XCTAssertEqual(read.count, 150)
        XCTAssertEqual(pending.knownFavouritesCloudIDs, ["p.xYUMXrPzza"])
        XCTAssertEqual(cloud.reads.count { $0.hasPrefix("lovedSongIDs(library:i.") }, 1)
    }

    /// Two remembered playlists that can't be told apart, and one a like from here is overdue in,
    /// may give way to another list once read whole: no first page is handed over.
    func testRememberedPlaylistsThatMayGiveWayHandOverNoFirstPage() async throws {
        let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_800_000_000))
        makeEditor(now: { clock.withLock { $0 } })
        let songs = try (0..<150).map { try AppleMusicFixtures.song(id: "i.s\($0)", title: "Song \($0)") }
        cloud.lovedIDs = Set(songs.map(\.id.rawValue))
        cloud.readOnlyIDs = ["p.smart", "p.xYUMXrPzza"]
        for id in cloud.readOnlyIDs { cloud.songsByPlaylist[id] = songs }
        pending.recordFavourites(
            cloud.readOnlyIDs.map { AppleMusicFavouritesList(cloudID: $0, songs: songs) })
        let tied = try await editor.favouriteSongs { _ in XCTFail("handed over one of two tied playlists") }
        XCTAssertEqual(tied.count, 150)

        cloud.readOnlyIDs = ["p.smart"]
        pending.recordFavourites([AppleMusicFavouritesList(cloudID: "p.smart", songs: songs)])
        pending.recordLovedSong(Self.track(id: "new", name: "new"), keys: ["new"])
        clock.withLock { $0 += AppleMusicPendingLibraryEdits.favouritesCatchUp }
        let overdue = try await editor.favouriteSongs { _ in XCTFail("handed over a page before the comparison") }
        XCTAssertEqual(overdue.count, 150)
    }

    /// The first page alone ends no pending edit: a song liked or unliked moments ago can be on a
    /// later page.
    func testTheFirstPageOfFavouriteSongsEndsNoPendingEdit() {
        let row: (String) -> (track: MusicTrack, keys: Set<String>) = { (Self.track(id: $0, name: $0), [$0]) }
        pending.recordLovedSong(Self.track(id: "new", name: "new"), keys: ["new"])
        pending.recordUnlovedSong(["later"])

        XCTAssertEqual(
            pending.applied(toFavourites: [row("new"), row("a")], isComplete: false).map(\.id), ["new", "a"])
        XCTAssertNil(pending.isLoved(["b"]), "what the page lacks isn't known to be unliked")
        XCTAssertEqual(pending.applied(toFavourites: [row("a")], isComplete: false).map(\.id), ["new", "a"])
        XCTAssertEqual(
            pending.applied(toFavourites: [row("new"), row("a"), row("later")]).map(\.id), ["new", "a"],
            "the unlike still holds in the whole read")
    }

    /// The live reads: page two is requested only after page one was handed over.
    func testAPlaylistsFirstPageIsHandedOverBetweenItsRequests() async throws {
        let page = { (id: String, next: String?) -> Data in
            var object: [String: Any] = [
                "data": [
                    [
                        "id": id, "type": "library-songs",
                        "attributes": ["name": id, "artistName": "Artist", "genreNames": [String]()],
                    ]
                ]
            ]
            object["next"] = next
            return try JSONSerialization.data(withJSONObject: object)
        }
        let events = OSAllocatedUnfairLock(initialState: [String]())
        let library = MusicDataRequestCloudLibrary { request in
            let query = request.url?.query ?? ""
            events.withLock { $0.append(query) }
            return try query.contains("offset=100")
                ? page("i.2", nil) : page("i.1", "/v1/me/library/playlists/p.f/tracks?offset=100")
        }

        let songs = try await library.playlistTracks(cloudPlaylistID: "p.f", maxPages: 5) { first in
            events.withLock { $0.append("handed over \(first.map(\.id.rawValue))") }
        }

        XCTAssertEqual(events.withLock { $0 }, ["limit=100", #"handed over ["i.1"]"#, "offset=100"])
        XCTAssertEqual(songs.map(\.id.rawValue), ["i.1", "i.2"])
    }

    /// Looking for Favourite Songs reads one page of each other read-only playlist: a long smart
    /// playlist that isn't it isn't read whole.
    func testLookingForFavouriteSongsReadsOnePageOfEachOtherPlaylist() async throws {
        cloud.readOnlyIDs = ["p.smart", "p.xYUMXrPzza"]
        cloud.songsByPlaylist["p.smart"] = try (0..<250).map {
            try AppleMusicFixtures.song(id: "i.smart\($0)", title: "Smart \($0)")
        }
        cloud.songsByPlaylist["p.xYUMXrPzza"] = try (0..<150).map {
            try AppleMusicFixtures.song(id: "i.fav\($0)", title: "Favourite \($0)")
        }
        cloud.lovedIDs = Set((0..<150).map { "i.fav\($0)" })

        let songs = try await editor.favouriteSongs()

        XCTAssertEqual(songs.count, 150, "Favourite Songs itself is read whole")
        XCTAssertEqual(
            cloud.reads.filter { $0.hasPrefix("playlistTracks") },
            [
                "playlistTracks(p.smart, pages:1)", "playlistTracks(p.xYUMXrPzza, pages:1)",
                "playlistTracks(p.xYUMXrPzza)",
            ])
    }

    /// A smart playlist of loved songs only ("Top 25 Most Played", every song loved), listed
    /// before Favourite Songs, passes the loved check too; Favourite Songs holds every loved song,
    /// so the longer one is Liked Songs.
    func testAShorterPlaylistOfLovedSongsIsntTakenForFavouriteSongs() async throws {
        cloud.readOnlyIDs = ["p.top25", "p.xYUMXrPzza"]
        cloud.songsByPlaylist["p.top25"] = try (0..<25).map {
            try AppleMusicFixtures.song(id: "i.fav\($0)", title: "Favourite \($0)")
        }
        cloud.songsByPlaylist["p.xYUMXrPzza"] = try (0..<32).map {
            try AppleMusicFixtures.song(id: "i.fav\($0)", title: "Favourite \($0)")
        }
        cloud.lovedIDs = Set((0..<32).map { "i.fav\($0)" })

        let songs = try await editor.favouriteSongs()

        XCTAssertEqual(songs.count, 32)
        XCTAssertEqual(pending.knownFavouritesCloudIDs, ["p.xYUMXrPzza"])
    }

    /// A smart playlist of recently added songs that starts with 20 loved ones isn't Favourite
    /// Songs: songs further down aren't loved.
    func testAPlaylistThatOnlyStartsWithLovedSongsIsntFavouriteSongs() async throws {
        cloud.readOnlyIDs = ["p.recent", "p.xYUMXrPzza"]
        cloud.songsByPlaylist["p.recent"] = try (0..<60).map {
            try AppleMusicFixtures.song(id: "i.recent\($0)", title: "Recent \($0)")
        }
        cloud.songsByPlaylist["p.xYUMXrPzza"] = try (0..<20).map {
            try AppleMusicFixtures.song(id: "i.recent\($0)", title: "Recent \($0)")
        }
        cloud.lovedIDs = Set((0..<20).map { "i.recent\($0)" })

        let songs = try await editor.favouriteSongs()

        XCTAssertEqual(songs.count, 20)
        XCTAssertEqual(pending.knownFavouritesCloudIDs, ["p.xYUMXrPzza"])
    }

    /// A 21-song smart playlist whose first 20 are loved and whose last isn't: every song of a
    /// playlist of one page is checked, so it doesn't beat the real 20-song Favourite Songs.
    func testAPlaylistWithOneUnlovedSongAtTheEndIsntFavouriteSongs() async throws {
        cloud.readOnlyIDs = ["p.smart", "p.xYUMXrPzza"]
        cloud.songsByPlaylist["p.smart"] = try (0..<21).map {
            try AppleMusicFixtures.song(id: "i.s\($0)", title: "Song \($0)")
        }
        cloud.songsByPlaylist["p.xYUMXrPzza"] = try (0..<20).map {
            try AppleMusicFixtures.song(id: "i.s\($0)", title: "Song \($0)")
        }
        cloud.lovedIDs = Set((0..<20).map { "i.s\($0)" })

        let songs = try await editor.favouriteSongs()

        XCTAssertEqual(songs.count, 20)
        XCTAssertEqual(pending.knownFavouritesCloudIDs, ["p.xYUMXrPzza"])
    }

    /// A 101-song smart playlist whose only unloved song (the 22nd) the spread doesn't reach
    /// would beat the real 100-song Favourite Songs on length; the songs it has beyond it are
    /// checked, each one, so it doesn't.
    func testALongerPlaylistWithAnUnlovedSongTheSpreadMissesIsntFavouriteSongs() async throws {
        let lovedIDs = (0..<101).filter { $0 != 21 }.map { "i.s\($0)" }
        cloud.readOnlyIDs = ["p.smart", "p.xYUMXrPzza"]
        cloud.songsByPlaylist["p.smart"] = try (0..<101).map {
            try AppleMusicFixtures.song(id: "i.s\($0)", title: "Song \($0)")
        }
        cloud.songsByPlaylist["p.xYUMXrPzza"] = try lovedIDs.map { try AppleMusicFixtures.song(id: $0, title: $0) }
        cloud.lovedIDs = Set(lovedIDs)
        XCTAssertFalse(
            AppleMusicLibraryEditor.restSample(try XCTUnwrap(cloud.songsByPlaylist["p.smart"])).map(\.id.rawValue)
                .contains("i.s21"), "the spread alone misses it")

        let songs = try await editor.favouriteSongs()

        XCTAssertEqual(songs.count, 100)
        XCTAssertEqual(pending.knownFavouritesCloudIDs, ["p.xYUMXrPzza"])
    }

    // MARK: - Favourite Songs next to other playlists of loved songs (#1293)

    private func favourites(_ numbers: some Sequence<Int>) throws -> [Song] {
        try numbers.map { try AppleMusicFixtures.song(id: "i.fav\($0)", title: "Favourite \($0)") }
    }

    /// I unlike a song on my phone and Favourite Songs still lists it for a moment. It stays Liked
    /// Songs; "Top 25 Most Played", all loved, doesn't take its place.
    func testAnUnlikeElsewhereDoesntHandLikedSongsToAShorterLovedPlaylist() async throws {
        cloud.readOnlyIDs = ["p.top25", "p.xYUMXrPzza"]
        cloud.songsByPlaylist["p.top25"] = try favourites(5..<30)
        cloud.songsByPlaylist["p.xYUMXrPzza"] = try favourites(0..<40)
        cloud.lovedIDs = Set((0..<40).map { "i.fav\($0)" })
        _ = try await editor.favouriteSongs()

        cloud.lovedIDs.remove("i.fav0")
        let behind = try await editor.favouriteSongs()
        XCTAssertEqual(behind.count, 40, "still Favourite Songs, not the 25 songs")
        XCTAssertEqual(pending.knownFavouritesCloudIDs, ["p.xYUMXrPzza"])

        cloud.songsByPlaylist["p.xYUMXrPzza"] = try favourites(1..<40)
        let caughtUp = try await editor.favouriteSongs()
        XCTAssertEqual(caughtUp.count, 39)
        XCTAssertEqual(pending.knownFavouritesCloudIDs, ["p.xYUMXrPzza"])
    }

    /// A remembered playlist that keeps listing the same unloved song for over an hour isn't
    /// catching up: Favourite Songs is looked for again. An unlike seen first after that hour is.
    func testAnUnlovedSongThatStaysMakesTheSearchStartAgain() async throws {
        let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_800_000_000))
        makeEditor(now: { clock.withLock { $0 } })
        cloud.readOnlyIDs = ["p.smart", "p.xYUMXrPzza"]
        cloud.songsByPlaylist["p.smart"] = try favourites(0..<10)
        cloud.songsByPlaylist["p.xYUMXrPzza"] = try favourites(0..<9)
        cloud.lovedIDs = Set((0..<10).map { "i.fav\($0)" })
        _ = try await editor.favouriteSongs()
        XCTAssertEqual(pending.knownFavouritesCloudIDs, ["p.smart"])

        clock.withLock { $0 += 5 * AppleMusicPendingLibraryEdits.favouritesCatchUp }
        cloud.lovedIDs.remove("i.fav9")
        _ = try await editor.favouriteSongs()
        XCTAssertEqual(pending.knownFavouritesCloudIDs, ["p.smart"], "may be catching up")

        clock.withLock { $0 += AppleMusicPendingLibraryEdits.favouritesCatchUp }
        let songs = try await editor.favouriteSongs()
        XCTAssertEqual(songs.count, 9)
        XCTAssertEqual(pending.knownFavouritesCloudIDs, ["p.xYUMXrPzza"])
    }

    /// I unlike my 20 newest favourites on my phone at once, so none of the first songs Favourite
    /// Songs still lists is loved. The ones after them are: a shorter playlist doesn't take over.
    func testManyUnlikesElsewhereAtOnceDontHandLikedSongsToAShorterLovedPlaylist() async throws {
        cloud.readOnlyIDs = ["p.oldest", "p.xYUMXrPzza"]
        cloud.songsByPlaylist["p.oldest"] = try favourites(30..<40)
        cloud.songsByPlaylist["p.xYUMXrPzza"] = try favourites(0..<40)
        cloud.lovedIDs = Set((0..<40).map { "i.fav\($0)" })
        _ = try await editor.favouriteSongs()

        cloud.lovedIDs = Set((20..<40).map { "i.fav\($0)" })
        _ = try await editor.favouriteSongs()
        XCTAssertEqual(pending.knownFavouritesCloudIDs, ["p.xYUMXrPzza"])

        cloud.songsByPlaylist["p.xYUMXrPzza"] = try favourites(20..<40)
        let caughtUp = try await editor.favouriteSongs()
        XCTAssertEqual(caughtUp.count, 20)
        XCTAssertEqual(pending.knownFavouritesCloudIDs, ["p.xYUMXrPzza"])
    }

    /// The 21st unloved song, seen below the first 20, moves up when they are dropped. Its hour
    /// started when it was first seen, not when it moved up.
    func testAnUnlovedSongBelowTheFirstOnesKeepsItsHourWhenItMovesUp() async throws {
        let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_800_000_000))
        makeEditor(now: { clock.withLock { $0 } })
        cloud.readOnlyIDs = ["p.smart", "p.xYUMXrPzza"]
        cloud.songsByPlaylist["p.smart"] = try favourites(0..<40)
        cloud.songsByPlaylist["p.xYUMXrPzza"] = try favourites(21..<40)
        cloud.lovedIDs = Set((0..<40).map { "i.fav\($0)" })
        _ = try await editor.favouriteSongs()

        cloud.lovedIDs = Set((21..<40).map { "i.fav\($0)" })
        _ = try await editor.favouriteSongs()
        clock.withLock { $0 += AppleMusicPendingLibraryEdits.favouritesCatchUp / 2 }
        cloud.songsByPlaylist["p.smart"] = try favourites(20..<40)
        _ = try await editor.favouriteSongs()
        XCTAssertEqual(pending.knownFavouritesCloudIDs, ["p.smart"], "may be catching up")

        clock.withLock { $0 += AppleMusicPendingLibraryEdits.favouritesCatchUp / 2 }
        _ = try await editor.favouriteSongs()
        XCTAssertEqual(pending.knownFavouritesCloudIDs, ["p.xYUMXrPzza"])
    }

    /// The hourly comparison a missing like causes keeps the playlist, but not a fresh hour for
    /// the unloved song it lists.
    func testAComparisonDoesntRestartAnUnlovedSongsHour() async throws {
        let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_800_000_000))
        makeEditor(now: { clock.withLock { $0 } })
        cloud.readOnlyIDs = ["p.smart", "p.xYUMXrPzza"]
        cloud.songsByPlaylist["p.smart"] = try favourites(0..<10)
        cloud.songsByPlaylist["p.xYUMXrPzza"] = try favourites(0..<9)
        cloud.lovedIDs = Set((0..<10).map { "i.fav\($0)" })
        _ = try await editor.favouriteSongs()
        pending.recordLovedSong(nil, keys: ["i.elsewhere"])

        // Half an hour in, the unlike is first seen; at the hour the missing like compares.
        clock.withLock { $0 += AppleMusicPendingLibraryEdits.favouritesCatchUp / 2 }
        cloud.lovedIDs.remove("i.fav9")
        _ = try await editor.favouriteSongs()
        clock.withLock { $0 += AppleMusicPendingLibraryEdits.favouritesCatchUp / 2 }
        cloud.songsByPlaylist["p.xYUMXrPzza"] = []
        cloud.reads = []
        _ = try await editor.favouriteSongs()
        XCTAssertTrue(cloud.reads.contains("readOnlyPlaylistIDs"), "compared")
        XCTAssertEqual(pending.knownFavouritesCloudIDs, ["p.smart"])

        cloud.songsByPlaylist["p.xYUMXrPzza"] = try favourites(0..<9)
        clock.withLock { $0 += AppleMusicPendingLibraryEdits.favouritesCatchUp / 2 }
        _ = try await editor.favouriteSongs()
        XCTAssertEqual(pending.knownFavouritesCloudIDs, ["p.xYUMXrPzza"])
    }

    /// The songs only Favourite Songs has read as loved by their catalog ID alone (#1295): they
    /// count as loved when it is compared with a shorter playlist of loved songs.
    func testSongsLovedByTheirCatalogIDCountWhenChoosingFavouriteSongs() async throws {
        let shared = try favourites(0..<10)
        cloud.readOnlyIDs = ["p.small", "p.xYUMXrPzza"]
        cloud.songsByPlaylist["p.small"] = shared
        cloud.songsByPlaylist["p.xYUMXrPzza"] =
            try (0..<3).map {
                try AppleMusicFixtures.song(id: "i.liked\($0)", title: "Liked \($0)", catalogID: "100\($0)")
            } + shared
        cloud.lovedIDs = Set((0..<10).map { "i.fav\($0)" } + (0..<3).map { "100\($0)" })

        let songs = try await editor.favouriteSongs()

        XCTAssertEqual(songs.count, 13)
        XCTAssertEqual(pending.knownFavouritesCloudIDs, ["p.xYUMXrPzza"])
    }

    /// 3000 favourites and a small playlist of loved songs: choosing takes one ratings read of 25
    /// songs, not one for every 25 of the 2990 songs it lacks.
    func testChoosingBetweenLovedPlaylistsStaysFastWithThousandsOfFavourites() async throws {
        cloud.readOnlyIDs = ["p.small", "p.xYUMXrPzza"]
        cloud.songsByPlaylist["p.small"] = try favourites(0..<10)
        cloud.songsByPlaylist["p.xYUMXrPzza"] = try favourites(0..<3000)
        cloud.lovedIDs = Set((0..<3000).map { "i.fav\($0)" })

        let songs = try await editor.favouriteSongs()

        XCTAssertEqual(songs.count, 3000)
        XCTAssertEqual(pending.knownFavouritesCloudIDs, ["p.xYUMXrPzza"])
        XCTAssertEqual(
            cloud.reads.filter { $0.hasPrefix("lovedSongIDs") }.count, 4,
            "the small one's songs, the long one's first songs and spread, and the comparison")
    }

    /// Two songs liked here moments ago are in a smart playlist already and not yet in Favourite
    /// Songs. They say nothing about either playlist; the unloved song next to them does.
    func testSongsLikedMomentsAgoDontOutvoteAnUnlovedOne() async throws {
        cloud.readOnlyIDs = ["p.smart", "p.xYUMXrPzza"]
        // 105 songs, so the check of a long playlist (a spread) passes over the unloved 23rd.
        let smart = try favourites(0..<105)
        cloud.songsByPlaylist["p.smart"] = smart
        cloud.songsByPlaylist["p.xYUMXrPzza"] = try favourites((0..<105).filter { ![22, 50, 51].contains($0) })
        cloud.lovedIDs = Set((0..<105).filter { $0 != 22 }.map { "i.fav\($0)" })
        XCTAssertFalse(AppleMusicLibraryEditor.restSample(smart).contains { $0.id.rawValue == "i.fav22" })
        pending.recordLovedSong(nil, keys: ["i.fav50"])
        pending.recordLovedSong(nil, keys: ["i.fav51"])

        _ = try await editor.favouriteSongs()

        XCTAssertEqual(pending.knownFavouritesCloudIDs, ["p.xYUMXrPzza"])
    }

    /// A smart playlist sorted its own way that mirrors Favourite Songs: later reads go straight to
    /// the two, and once a new favourite is on top of one of them, that one's order is shown.
    func testAMirrorOfFavouriteSongsStaysFastAndKeepsItsOrder() async throws {
        cloud.readOnlyIDs = ["p.smart", "p.xYUMXrPzza"]
        cloud.songsByPlaylist["p.smart"] = try favourites(0..<3)
        cloud.songsByPlaylist["p.xYUMXrPzza"] = try favourites((0..<3).reversed())
        cloud.lovedIDs = Set((0..<5).map { "i.fav\($0)" })
        _ = try await editor.favouriteSongs()

        cloud.reads = []
        cloud.songsByPlaylist["p.smart"] = try favourites(0..<4)
        cloud.songsByPlaylist["p.xYUMXrPzza"] = try favourites((0..<4).reversed())
        for _ in 0..<2 {
            let songs = try await editor.favouriteSongs()
            XCTAssertEqual(songs.map(\.id.rawValue), ["i.fav3", "i.fav2", "i.fav1", "i.fav0"], "newest first")
        }
        XCTAssertFalse(cloud.reads.contains("readOnlyPlaylistIDs"), "no search")
        XCTAssertEqual(cloud.reads.count, 6, "both playlists and one ratings read, each time")

        // The mirror drops a song I unliked on my phone before Favourite Songs does.
        cloud.lovedIDs.remove("i.fav1")
        cloud.songsByPlaylist["p.smart"] = try favourites([0, 2, 3])
        _ = try await editor.favouriteSongs()
        XCTAssertEqual(pending.knownFavouritesCloudIDs, ["p.xYUMXrPzza", "p.smart"], "the mirror doesn't win")
    }

    /// Favourite Songs and its mirror are both remembered. I delete the mirror while Favourite
    /// Songs still lists a song I unliked on my phone, on top or far down: "Top 25", all loved,
    /// doesn't take over.
    func testADeletedMirrorDoesntHandLikedSongsToAShorterLovedPlaylist() async throws {
        cloud.readOnlyIDs = ["p.mirror", "p.top25", "p.xYUMXrPzza"]
        cloud.songsByPlaylist["p.mirror"] = try favourites(0..<40)
        cloud.songsByPlaylist["p.top25"] = try favourites(5..<30)
        cloud.songsByPlaylist["p.xYUMXrPzza"] = try favourites(0..<40)
        cloud.lovedIDs = Set((0..<40).map { "i.fav\($0)" })
        _ = try await editor.favouriteSongs()
        XCTAssertEqual(pending.knownFavouritesCloudIDs, ["p.mirror", "p.xYUMXrPzza"])

        cloud.readOnlyIDs = ["p.top25", "p.xYUMXrPzza"]
        cloud.songsByPlaylist["p.mirror"] = []
        for unliked in [36, 0] {
            cloud.lovedIDs = Set((0..<40).filter { $0 != unliked }.map { "i.fav\($0)" })
            let behind = try await editor.favouriteSongs()
            XCTAssertEqual(behind.count, 40, "still Favourite Songs, not the 25 songs")
        }

        cloud.songsByPlaylist["p.xYUMXrPzza"] = try favourites(1..<40)
        let caughtUp = try await editor.favouriteSongs()
        XCTAssertEqual(caughtUp.count, 39)
    }

    /// A new favourite only Favourite Songs takes tells it from its mirror, also while it still
    /// lists a song far down that I unliked on my phone: "Top 25" doesn't take over.
    func testANewFavouriteNextToAnUnlikeElsewhereSettlesATieOnFavouriteSongs() async throws {
        cloud.readOnlyIDs = ["p.mirror", "p.top25", "p.xYUMXrPzza"]
        cloud.songsByPlaylist["p.mirror"] = try favourites(1..<40)
        cloud.songsByPlaylist["p.top25"] = try favourites(5..<30)
        cloud.songsByPlaylist["p.xYUMXrPzza"] = try favourites(1..<40)
        cloud.lovedIDs = Set((0..<40).map { "i.fav\($0)" })
        _ = try await editor.favouriteSongs()
        XCTAssertEqual(pending.knownFavouritesCloudIDs, ["p.mirror", "p.xYUMXrPzza"])

        cloud.lovedIDs.remove("i.fav36")
        cloud.songsByPlaylist["p.xYUMXrPzza"] = try favourites(0..<40)
        let songs = try await editor.favouriteSongs()

        XCTAssertEqual(songs.count, 40)
        XCTAssertEqual(pending.knownFavouritesCloudIDs, ["p.xYUMXrPzza"])
    }

    /// I unlike a song in Wax and Favourite Songs drops it before the mirror does. The mirror is
    /// longer only by that song: it isn't settled on, by the next read or by a new search.
    func testAnUnlikeHereDoesntSettleATieOnTheMirror() async throws {
        cloud.readOnlyIDs = ["p.smart", "p.xYUMXrPzza"]
        cloud.songsByPlaylist["p.smart"] = try favourites(0..<4)
        cloud.songsByPlaylist["p.xYUMXrPzza"] = try favourites((0..<4).reversed())
        cloud.lovedIDs = Set((0..<4).map { "i.fav\($0)" })
        _ = try await editor.favouriteSongs()

        pending.recordUnlovedSong(["i.fav1"])
        cloud.lovedIDs.remove("i.fav1")
        cloud.songsByPlaylist["p.xYUMXrPzza"] = try favourites([3, 2, 0])
        cloud.reads = []
        _ = try await editor.favouriteSongs()
        XCTAssertEqual(pending.knownFavouritesCloudIDs, ["p.smart", "p.xYUMXrPzza"], "still tied")
        XCTAssertFalse(cloud.reads.contains("readOnlyPlaylistIDs"), "no search")

        pending.recordFavourites([])
        _ = try await editor.favouriteSongs()
        XCTAssertEqual(pending.knownFavouritesCloudIDs, ["p.smart", "p.xYUMXrPzza"], "a search finds the tie too")
    }

    /// Apple still lists a song I unliked elsewhere after the hour, and no other playlist passes:
    /// Liked Songs keeps showing Favourite Songs. Once none of its songs is loved, it is empty.
    func testFavouriteSongsFarBehindIsShownInsteadOfAnEmptyLikedSongs() async throws {
        let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_800_000_000))
        makeEditor(now: { clock.withLock { $0 } })
        cloud.readOnlyIDs = ["p.xYUMXrPzza"]
        cloud.songsByPlaylist["p.xYUMXrPzza"] = try favourites(0..<35)
        cloud.lovedIDs = Set((0..<35).map { "i.fav\($0)" })
        _ = try await editor.favouriteSongs()

        cloud.lovedIDs.remove("i.fav0")
        _ = try await editor.favouriteSongs()
        clock.withLock { $0 += AppleMusicPendingLibraryEdits.favouritesCatchUp }
        let behind = try await editor.favouriteSongs()
        XCTAssertEqual(behind.count, 35)
        XCTAssertEqual(pending.knownFavouritesCloudIDs, ["p.xYUMXrPzza"])

        cloud.lovedIDs = []
        let none = try await editor.favouriteSongs()
        XCTAssertEqual(none, [])
        XCTAssertEqual(pending.knownFavouritesCloudIDs, [])
    }

    /// A shorter playlist of loved songs was remembered. A like from here it doesn't list after an
    /// hour makes one comparison with the others, and the longer Favourite Songs wins back.
    func testALikeTheRememberedPlaylistNeverListsBringsFavouriteSongsBack() async throws {
        let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_800_000_000))
        makeEditor(now: { clock.withLock { $0 } })
        cloud.readOnlyIDs = ["p.top25"]
        cloud.songsByPlaylist["p.top25"] = try favourites(1..<4)
        cloud.songsByPlaylist["p.xYUMXrPzza"] = try favourites(0..<5)
        cloud.lovedIDs = Set((0..<5).map { "i.fav\($0)" })
        _ = try await editor.favouriteSongs()
        XCTAssertEqual(pending.knownFavouritesCloudIDs, ["p.top25"])

        cloud.readOnlyIDs = ["p.top25", "p.xYUMXrPzza"]
        pending.recordLovedSong(nil, keys: ["i.fav0"])
        let early = try await editor.favouriteSongs()
        XCTAssertEqual(early.count, 3, "it may only be catching up")

        clock.withLock { $0 += AppleMusicPendingLibraryEdits.favouritesCatchUp }
        let songs = try await editor.favouriteSongs()
        XCTAssertEqual(songs.count, 5)
        XCTAssertEqual(pending.knownFavouritesCloudIDs, ["p.xYUMXrPzza"])
    }

    /// A longer playlist is checked on a spread that ends with its last song.
    func testTheSpreadOverALongPlaylistEndsWithItsLastSong() throws {
        let songs = try (0..<1000).map { try AppleMusicFixtures.song(id: "i.s\($0)", title: "Song \($0)") }

        let sample = AppleMusicLibraryEditor.restSample(songs).map(\.id.rawValue)

        XCTAssertEqual(sample.count, AppleMusicCloudRequests.maxRatingIDs)
        XCTAssertEqual(sample.first, "i.s20")
        XCTAssertEqual(sample.last, "i.s999")
        XCTAssertEqual(
            AppleMusicLibraryEditor.restSample(Array(songs.prefix(100))).count, 80, "one page: all of the rest")
    }

    /// A song's liked state: a like or unlike from moments ago and the last Favourite Songs read
    /// answer without asking; any other song is asked about by its rating.
    func testSongStatusesAskRatingsOnlyForSongsNothingKnows() async throws {
        cloud.lovedIDs = ["1001"]
        let first = try await editor.songStatuses(ids: ["1001", "1002"])
        XCTAssertEqual(first, [true, false])
        XCTAssertEqual(cloud.reads, ["lovedSongIDs(library: catalog:1001,1002)"])

        _ = pending.applied(
            toFavourites: [(track: Self.track(id: "i.1", name: "Liked"), keys: Set(["i.1", "1003"]))])
        pending.recordUnlovedSong(["1001"])
        cloud.reads = []
        let second = try await editor.songStatuses(ids: ["1003", "1001", "1002"])
        XCTAssertEqual(second, [true, false, false], "a Favourite Songs read answers every song it saw")
        XCTAssertEqual(cloud.reads, [])
        XCTAssertEqual(editor.knownSongStatus(id: "1003"), true)
        XCTAssertEqual(editor.knownSongStatus(id: "1002"), false)
    }

    // MARK: - Albums

    func testSavingACatalogAlbumAddsItThroughTheAPI() async throws {
        lookup.albumsByID["1440"] = AppleMusicAlbumReference(
            itemID: "1440", catalogID: "1440", isInLibrary: false, librarySongs: [])

        try await editor.saveAlbums(ids: ["1440"])

        XCTAssertEqual(cloud.calls, ["addToLibrary(songs: albums:1440)"])
        let statuses = try await editor.albumStatuses(ids: ["1440"])
        XCTAssertEqual(statuses, [true])
    }

    /// #1268: saving an album only adds the album. None of its songs becomes liked.
    func testSavingAnAlbumLikesNoneOfItsSongs() async throws {
        lookup.albumsByID["1440"] = AppleMusicAlbumReference(
            itemID: "1440", catalogID: "1440", isInLibrary: false, librarySongs: [])

        try await editor.saveAlbums(ids: ["1440"])

        XCTAssertEqual(cloud.calls, ["addToLibrary(songs: albums:1440)"], "nothing is loved")
        XCTAssertEqual(pending.applied(toFavourites: []).map(\.id), [])
        let statuses = try await editor.songStatuses(ids: ["11", "12"])
        XCTAssertEqual(statuses, [false, false])
    }

    func testRemovingAnAlbumRemovesItsLibrarySongsThroughMusic() async throws {
        lookup.albumsByID["-24"] = AppleMusicAlbumReference(
            itemID: "-24", catalogID: "1440", isInLibrary: true,
            librarySongs: [
                Self.librarySong("i.1", catalog: "11", persistent: "000000000000000A"),
                Self.librarySong("i.2", catalog: "12", persistent: "000000000000000B"),
            ])

        try await editor.removeAlbums(ids: ["-24"])

        XCTAssertEqual(
            musicApp.calls,
            ["removeFromLibrary([persistentID(\"000000000000000A\"), persistentID(\"000000000000000B\")])"])
        let statuses = try await editor.albumStatuses(ids: ["-24"])
        XCTAssertEqual(statuses, [false])
        XCTAssertTrue(pending.isRemoved(["i.1"]))
    }

    // MARK: - Playlists

    func testCreatingAPlaylistGoesThroughTheAPIAndShowsAtOnce() async throws {
        cloud.createdPlaylistID = "p.3VKWkReubWBYJJ7"

        let summary = try await editor.createPlaylist(name: "Spotiglass test", ownerName: "You")

        XCTAssertEqual(summary.id, "p.3VKWkReubWBYJJ7")
        XCTAssertEqual(summary.ownerID, AppleMusicBrowsingProvider.libraryUserID)
        XCTAssertEqual(cloud.calls, ["createPlaylist(Spotiglass test)"])
        XCTAssertEqual(pending.applied(toPlaylists: []).map(\.name), ["Spotiglass test"])
    }

    func testAddingToANewPlaylistUsesItsCloudIDAndCatalogIDs() async throws {
        lookup.songsByID["i.9oJZd2gHPRg0YYW"] = Self.librarySong(
            "i.9oJZd2gHPRg0YYW", catalog: "506650076", persistent: "D620206AAF4A44E8")

        try await editor.addToPlaylist(playlistID: "p.3VKWkReubWBYJJ7", songIDs: ["i.9oJZd2gHPRg0YYW"])

        XCTAssertEqual(cloud.calls, ["addToPlaylist(p.3VKWkReubWBYJJ7,[songs:506650076])"])
    }

    /// MusicKit names a library playlist by persistent ID, the API by `p.` ID; the playlist's name
    /// is the bridge, and it has to be unique.
    func testAddingToALibraryPlaylistFindsItsCloudIDByName() async throws {
        lookup.playlistsByID["-107247429512612591"] = AppleMusicPlaylistReference(
            name: "Spotiglass test", musicAppPersistentID: "FE82FB07F4D3B511"
        )
        cloud.playlists = [
            AppleMusicCloudPlaylist(id: "p.other", name: "Italian"),
            AppleMusicCloudPlaylist(id: "p.3VKWkReubWBYJJ7", name: "Spotiglass test"),
        ]

        try await editor.addToPlaylist(playlistID: "-107247429512612591", songIDs: ["699902614"])

        XCTAssertEqual(cloud.calls, ["editablePlaylists", "addToPlaylist(p.3VKWkReubWBYJJ7,[songs:699902614])"])
    }

    func testTwoPlaylistsWithTheSameNameAreNotGuessed() async {
        lookup.playlistsByID["-1"] = AppleMusicPlaylistReference(name: "Mix", musicAppPersistentID: "FFFFFFFFFFFFFFFF")
        cloud.playlists = [
            AppleMusicCloudPlaylist(id: "p.a", name: "Mix"), AppleMusicCloudPlaylist(id: "p.b", name: "Mix"),
        ]

        await assertThrowsEditError(.ambiguousPlaylist) {
            try await self.editor.addToPlaylist(playlistID: "-1", songIDs: ["699902614"])
        }
        XCTAssertFalse(cloud.calls.contains { $0.hasPrefix("addToPlaylist") })
    }

    func testRemovingFromAPlaylistGoesThroughMusicWithPositions() async throws {
        lookup.songsByID["-3017376107758730008"] = AppleMusicSongReference(
            itemID: "-3017376107758730008", musicAppPersistentID: "D620206AAF4A44E8", isInLibrary: true
        )

        try await editor.removeFromPlaylist(
            playlistID: "-107247429512612591",
            removals: [(songID: "-3017376107758730008", positions: [1])],
            shownTracks: [Self.track(id: "-1", name: "Other"), Self.track(id: "-3017376107758730008", name: "Song")]
        )

        XCTAssertEqual(
            musicApp.calls,
            [
                "removeFromPlaylist(persistentID(\"FE82FB07F4D3B511\"),[persistentID(\"D620206AAF4A44E8\")@[1]])"
            ])
    }

    func testRenameAndDeleteFindAPlaylistByPersistentID() async throws {
        try await editor.renamePlaylist(playlistID: "-107247429512612591", name: "Spotiglass test renamed")
        try await editor.deletePlaylist(playlistID: "-107247429512612591")

        XCTAssertEqual(
            musicApp.calls,
            [
                "rename(persistentID(\"FE82FB07F4D3B511\"),Spotiglass test renamed)",
                "delete(persistentID(\"FE82FB07F4D3B511\"))",
            ])
    }

    func testRenameOfAPlaylistCreatedMomentsAgoFindsItByName() async throws {
        cloud.createdPlaylistID = "p.new"
        _ = try await editor.createPlaylist(name: "Spotiglass test", ownerName: "You")

        try await editor.renamePlaylist(playlistID: "p.new", name: "Renamed")
        try await editor.deletePlaylist(playlistID: "p.new")

        XCTAssertEqual(musicApp.calls, ["rename(name(\"Spotiglass test\"),Renamed)", "delete(name(\"Renamed\"))"])
        XCTAssertEqual(pending.applied(toPlaylists: []), [], "a deleted new playlist leaves the sidebar")
    }

    /// I have "Same", create another "Same" and delete the new one before it reaches Music: Music
    /// would find only the old one by name, so nothing may be sent.
    func testANewPlaylistNamedLikeAnOlderOneIsNeverFoundByName() async throws {
        cloud.createdPlaylistID = "p.new"
        _ = try await editor.createPlaylist(name: "Same", ownerName: "You", existingIDsWithSameName: ["-1"])

        await assertThrowsEditError(.ambiguousPlaylist) { try await self.editor.deletePlaylist(playlistID: "p.new") }
        await assertThrowsEditError(.ambiguousPlaylist) {
            try await self.editor.renamePlaylist(playlistID: "p.new", name: "Other")
        }
        XCTAssertEqual(musicApp.calls, [])
    }

    /// AppleScript ignores case: "mix" next to an older "Mix" is a namesake too.
    func testANamesakeThatDiffersOnlyInCaseStopsTheNameFallback() async {
        cloud.createdPlaylistID = "p.new"
        _ = try? await editor.createPlaylist(name: "mix", ownerName: "You")
        cloud.playlists = [
            AppleMusicCloudPlaylist(id: "p.new", name: "mix"), AppleMusicCloudPlaylist(id: "p.old", name: "Mix"),
        ]

        await assertThrowsEditError(.ambiguousPlaylist) { try await self.editor.deletePlaylist(playlistID: "p.new") }
        await assertThrowsEditError(.ambiguousPlaylist) {
            try await self.editor.renamePlaylist(playlistID: "p.new", name: "Other")
        }
        XCTAssertEqual(musicApp.calls, [])
    }

    /// The same when the namesake only shows in the cloud list (created elsewhere meanwhile).
    func testANamesakeInTheCloudStopsTheNameFallback() async {
        cloud.createdPlaylistID = "p.new"
        _ = try? await editor.createPlaylist(name: "Same", ownerName: "You")
        cloud.playlists = [
            AppleMusicCloudPlaylist(id: "p.new", name: "Same"), AppleMusicCloudPlaylist(id: "p.old", name: "Same"),
        ]

        await assertThrowsEditError(.ambiguousPlaylist) { try await self.editor.deletePlaylist(playlistID: "p.new") }
        XCTAssertEqual(musicApp.calls, [])
    }

    /// A and B exist; I rename A to B. An add right after, while the cloud list still says A and
    /// B, goes to A: its cloud ID was learned before the rename.
    func testAnAddAfterARenameGoesToTheRenamedPlaylist() async throws {
        lookup.playlistsByID["-1"] = AppleMusicPlaylistReference(name: "A", musicAppPersistentID: "FFFFFFFFFFFFFFFF")
        cloud.playlists = [
            AppleMusicCloudPlaylist(id: "p.a", name: "A"), AppleMusicCloudPlaylist(id: "p.b", name: "B"),
        ]

        try await editor.renamePlaylist(playlistID: "-1", name: "B")
        try await editor.addToPlaylist(playlistID: "-1", songIDs: ["699902614"])

        XCTAssertEqual(cloud.calls.last, "addToPlaylist(p.a,[songs:699902614])")
    }

    /// Without the cloud ID from before the rename, a stale cloud list is not guessed from.
    func testAnAddAfterARenameWaitsWhileTheCloudListIsStale() async {
        lookup.playlistsByID["-1"] = AppleMusicPlaylistReference(name: "A", musicAppPersistentID: "FFFFFFFFFFFFFFFF")
        pending.recordRenamedPlaylist("-1", name: "B")
        cloud.playlists = [
            AppleMusicCloudPlaylist(id: "p.a", name: "A"), AppleMusicCloudPlaylist(id: "p.b", name: "B"),
        ]

        await assertThrowsEditError(.notInMusicYet) {
            try await self.editor.addToPlaylist(playlistID: "-1", songIDs: ["699902614"])
        }
        XCTAssertFalse(cloud.calls.contains { $0.hasPrefix("addToPlaylist") })
    }

    func testADeniedMusicPermissionSurfacesAsItsOwnError() async {
        musicApp.error = AppleMusicLibraryEditError.musicControlDenied
        await assertThrowsEditError(.musicControlDenied) {
            try await self.editor.deletePlaylist(playlistID: "-1")
        }
        XCTAssertEqual(
            AppleMusicLibraryEditError.musicControlDenied.localizedDescription,
            SpotiglassL10n.string("appleMusic.edit.error.musicControlDenied")
        )
    }

    // MARK: - IDs

    func testPersistentIDsConvertToMusicsHexForm() {
        XCTAssertEqual(
            AppleMusicLibraryEditor.musicAppPersistentID(fromMusicKitID: "3925188320065120374"), "367911FB05FE6876")
        XCTAssertEqual(
            AppleMusicLibraryEditor.musicAppPersistentID(fromMusicKitID: "-3017376107758730008"), "D620206AAF4A44E8")
        XCTAssertEqual(
            AppleMusicLibraryEditor.musicAppPersistentID(fromMusicKitID: "-107247429512612591"), "FE82FB07F4D3B511")
        XCTAssertNil(AppleMusicLibraryEditor.musicAppPersistentID(fromMusicKitID: "i.aJGomv4H36dmrrA"))
        XCTAssertNil(AppleMusicLibraryEditor.musicAppPersistentID(fromMusicKitID: "p.3VKWkReubWBYJJ7"))
    }

    func testCatalogAndPersistentIDsAreToldApart() {
        XCTAssertTrue(MusicKitLibraryLookup.isCatalogID("699902614"))
        XCTAssertFalse(MusicKitLibraryLookup.isCatalogID("i.aJGomv4H36dmrrA"))
        XCTAssertFalse(MusicKitLibraryLookup.isCatalogID("3925188320065120374"))
        XCTAssertTrue(MusicKitLibraryLookup.isPersistentID("3925188320065120374"))
        XCTAssertTrue(MusicKitLibraryLookup.isPersistentID("-3017376107758730008"))
        XCTAssertFalse(MusicKitLibraryLookup.isPersistentID("699902614"))
    }

    /// JSON as MusicKit encodes a library song on macOS (trimmed from a real one).
    func testSongIdentityReadsTheIDsMusicKitEncodes() {
        let json = #"""
            {"id":"i.xrXvb5YUMXrPzza","type":"library-songs","attributes":{"name":"!ly (feat. Coez)","playParams":{"kind":"song","musicKit_persistentID":"260349940219299206","id":"i.xrXvb5YUMXrPzza","catalogId":"1677797557","musicKit_libraryID":"i.xrXvb5YUMXrPzza","isLibrary":true}}}
            """#
        let identity = AppleMusicSongIdentity(encoded: Data(json.utf8))

        XCTAssertEqual(identity.catalogID, "1677797557")
        XCTAssertEqual(identity.cloudLibraryID, "i.xrXvb5YUMXrPzza")
        XCTAssertEqual(identity.musicKitPersistentID, "260349940219299206")
        XCTAssertEqual(identity.keys(itemID: "i.xrXvb5YUMXrPzza"), ["i.xrXvb5YUMXrPzza", "1677797557"])
    }

    /// A library song MusicKit has only on this Mac: no cloud ID, catalog ID in `meta`.
    func testSongIdentityFallsBackToTheIdentifierSet() {
        let json = #"""
            {"id":"-4954366973876942249","type":"songs","attributes":{"name":"#BrooklynBloodPop!"},"meta":{"musicKit_identifierSet":{"deviceLocalID":{"value":"-4954366973876942249"},"catalogID":{"kind":"subscriptionAdamID","value":"1600513002"}}}}
            """#
        let identity = AppleMusicSongIdentity(encoded: Data(json.utf8))

        XCTAssertEqual(identity.catalogID, "1600513002")
        XCTAssertNil(identity.cloudLibraryID)
        XCTAssertEqual(identity.musicKitPersistentID, "-4954366973876942249")
    }

    /// Past the bound the least recently used references go, not the first ones remembered: a
    /// playlist read first and read again keeps its rows editable (#400, #381).
    func testSongReferenceRegistryEvictsTheLeastRecentlyUsed() {
        let registry = AppleMusicSongReferenceRegistry()
        let max = AppleMusicSongReferenceRegistry.maxEntries
        for index in 0..<max {
            registry.remember(AppleMusicSongReference(itemID: "\(index)", isInLibrary: true))
        }
        XCTAssertNotNil(registry.reference(for: "0"), "the first playlist row is used again")
        for index in max..<(2 * max) {
            registry.remember(AppleMusicSongReference(itemID: "\(index)", isInLibrary: true))
            if index.isMultiple(of: 100) { XCTAssertNotNil(registry.reference(for: "0")) }
        }
        XCTAssertNotNil(registry.reference(for: "0"))
        XCTAssertNil(registry.reference(for: "1"), "a reference nobody used again is dropped")
        XCTAssertNotNil(registry.reference(for: "\(2 * max - 1)"))
    }

    /// A song listed in my library names its catalog ID; the same song played from the catalog
    /// doesn't name its library ID. From either ID the registry finds the other (#989), so a heart
    /// and a song menu that each use one know it's the same song.
    func testTheSameSongIsFoundFromItsCatalogAndItsLibraryID() {
        let registry = AppleMusicSongReferenceRegistry()
        registry.remember(
            AppleMusicSongReference(itemID: "i.lib1", catalogID: "1440", cloudLibraryID: "i.lib1", isInLibrary: true))
        registry.remember(AppleMusicSongReference(itemID: "2000", isInLibrary: false))

        XCTAssertEqual(
            registry.matchKeys(of: ["1440", "i.lib1", "2000", "3000"]),
            ["1440": ["i.lib1"], "i.lib1": ["1440"], "2000": []],
            "a song it has never listed has no entry")
    }

    // MARK: - Helpers

    static func track(id: String, name: String, artist: String = "Kraftwerk", album: String? = nil) -> MusicTrack {
        MusicTrack(
            id: id,
            name: name,
            artists: [artist],
            albumArtworkURL: nil,
            albumName: album,
            durationMilliseconds: 1000,
            isExplicit: false,
            isPlayable: true,
            linkedFromID: nil,
            uri: "applemusic:song:\(id)"
        )
    }

    static func librarySong(_ id: String, catalog: String, persistent: String) -> AppleMusicSongReference {
        AppleMusicSongReference(
            itemID: id,
            catalogID: catalog,
            cloudLibraryID: id.hasPrefix("i.") ? id : nil,
            musicAppPersistentID: persistent,
            isInLibrary: true,
            title: "Song \(id)",
            artistName: "Artist"
        )
    }
}

// MARK: - Pending edits

final class AppleMusicPendingLibraryEditsTests: XCTestCase {
    private func summary(_ id: String, _ name: String) -> MusicPlaylistSummary {
        MusicPlaylistSummary(
            id: id, name: name, ownerID: "apple-music-library", ownerName: "You", imageURL: nil, trackCount: nil,
            snapshotID: "applemusic")
    }

    func testCreatedPlaylistStaysUntilTheLibraryShowsOneWithItsName() {
        let pending = AppleMusicPendingLibraryEdits()
        pending.recordCreatedPlaylist(summary("p.new", "Spotiglass test"))

        XCTAssertEqual(pending.applied(toPlaylists: [summary("-1", "Italian")]).map(\.id), ["p.new", "-1"])
        // The library on this Mac now has it, under its persistent ID.
        XCTAssertEqual(
            pending.applied(toPlaylists: [summary("-2", "Spotiglass test"), summary("-1", "Italian")]).map(\.id),
            ["-2", "-1"])
        XCTAssertEqual(
            pending.applied(toPlaylists: [summary("-1", "Italian")]).map(\.id), ["-1"], "reconciled: not shown twice")
    }

    /// A new playlist named like one I already have stays until the library lists a second one.
    func testCreatedPlaylistWithAnExistingNameStaysUntilTheNewOneShows() {
        let pending = AppleMusicPendingLibraryEdits()
        pending.recordCreatedPlaylist(summary("p.new", "Same"), existingIDsWithSameName: ["-1"])

        XCTAssertEqual(pending.applied(toPlaylists: [summary("-1", "Same")]).map(\.id), ["p.new", "-1"])
        XCTAssertEqual(pending.createdPlaylist(id: "p.new")?.name, "Same", "rename and delete still find it")
        XCTAssertEqual(
            pending.applied(toPlaylists: [summary("-2", "Same"), summary("-1", "Same")]).map(\.id), ["-2", "-1"])
        XCTAssertNil(pending.createdPlaylist(id: "p.new"))
    }

    /// A new playlist whose name reads as the stand-in isn't the nameless one already there,
    /// although both show "Untitled Playlist" (#547).
    func testCreatedPlaylistIsMatchedByItsNameAsSentNotTheStandIn() {
        let pending = AppleMusicPendingLibraryEdits()
        pending.recordCreatedPlaylist(summary("p.new", "Lista sin título"))

        XCTAssertEqual(pending.applied(toPlaylists: [summary("-1", "")]).map(\.id), ["p.new", "-1"])
        XCTAssertEqual(
            pending.applied(toPlaylists: [summary("-2", "Lista sin título"), summary("-1", "")]).map(\.id),
            ["-2", "-1"]
        )
    }

    func testRenamedAndDeletedPlaylistsShowTheEditUntilTheLibraryDoes() {
        let pending = AppleMusicPendingLibraryEdits()
        pending.recordRenamedPlaylist("-1", name: "New")
        pending.recordDeletedPlaylist("-2")
        let stale = [summary("-1", "Old"), summary("-2", "Gone")]

        XCTAssertEqual(pending.applied(toPlaylists: stale).map(\.name), ["New"])
        XCTAssertEqual(pending.applied(toPlaylists: [summary("-1", "New")]).map(\.name), ["New"])
        XCTAssertNil(pending.renamedName(for: "-1"), "reconciled once the library shows the new name")
        XCTAssertEqual(
            pending.applied(toPlaylists: [summary("-2", "Gone")]).map(\.name), ["Gone"],
            "the deletion ended once the library no longer listed the playlist")
    }

    func testLikedSongsShowLikesOnTopAndHideUnlikes() {
        let pending = AppleMusicPendingLibraryEdits()
        let liked = AppleMusicLibraryEditorTests.track(id: "699902614", name: "Computer Love")
        pending.recordLovedSong(liked, keys: ["699902614"])
        pending.recordUnlovedSong(["i.gone"])
        let favourites = [
            (track: AppleMusicLibraryEditorTests.track(id: "i.kept", name: "Kept"), keys: Set(["i.kept", "1"])),
            (track: AppleMusicLibraryEditorTests.track(id: "i.gone", name: "Gone"), keys: Set(["i.gone", "2"])),
        ]

        XCTAssertEqual(pending.applied(toFavourites: favourites).map(\.id), ["699902614", "i.kept"])

        // Favourite Songs has caught up: the like shows under its library ID, the unlike is gone.
        let caughtUp = [
            (
                track: AppleMusicLibraryEditorTests.track(id: "i.new", name: "Computer Love"),
                keys: Set(["i.new", "699902614"])
            ),
            (track: AppleMusicLibraryEditorTests.track(id: "i.kept", name: "Kept"), keys: Set(["i.kept", "1"])),
        ]
        XCTAssertEqual(pending.applied(toFavourites: caughtUp).map(\.id), ["i.new", "i.kept"])
        XCTAssertEqual(pending.isLoved(["i.gone"]), false, "the read no longer lists it")
        XCTAssertEqual(pending.isLoved(["699902614"]), true)
        XCTAssertNil(AppleMusicPendingLibraryEdits().isLoved(["1"]), "unknown before the first read")
    }

    func testPlaylistRemovalKeepsTheOtherOccurrences() {
        let pending = AppleMusicPendingLibraryEdits()
        let song = AppleMusicLibraryEditorTests.track(id: "-30", name: "Twice")
        // The playlist listed the song twice, one was removed.
        pending.recordPlaylistRemoval(at: [1], playlistID: "-1", shown: [song, song])

        let stale = [(track: song, keys: Set(["-30"])), (track: song, keys: Set(["-30"]))]
        XCTAssertEqual(pending.applied(toPlaylistTracks: stale, playlistID: "-1").count, 1)
        let caughtUp = [(track: song, keys: Set(["-30"]))]
        XCTAssertEqual(
            pending.applied(toPlaylistTracks: caughtUp, playlistID: "-1").count, 1, "the kept occurrence stays")
        XCTAssertFalse(pending.hasPendingTracks(playlistID: "-1"))
    }

    func testPlaylistAdditionsShowUntilTheLibraryHasThem() {
        let pending = AppleMusicPendingLibraryEdits()
        let added = AppleMusicLibraryEditorTests.track(id: "506650076", name: "Disparate Youth")
        pending.recordPlaylistAdditions(
            [(added, AppleMusicSongReference(itemID: "i.9", catalogID: "506650076", isInLibrary: true))], route: .api,
            playlistID: "-1", shown: []
        )

        XCTAssertEqual(pending.applied(toPlaylistTracks: [], playlistID: "-1").map(\.id), ["506650076"])
        let caughtUp = [
            (
                track: AppleMusicLibraryEditorTests.track(id: "-30", name: "Disparate Youth"),
                keys: Set(["-30", "506650076"])
            )
        ]
        XCTAssertEqual(pending.applied(toPlaylistTracks: caughtUp, playlistID: "-1").map(\.id), ["-30"])
    }

    /// In [A, B, A] I remove the first A: a stale read shows [B, A], not [A, B].
    func testRemovingOneOfTwoCopiesHidesTheCopyThatWasPicked() {
        let pending = AppleMusicPendingLibraryEdits()
        let a = AppleMusicLibraryEditorTests.track(id: "-30", name: "A")
        let b = AppleMusicLibraryEditorTests.track(id: "-31", name: "B")
        pending.recordPlaylistRemoval(at: [0], playlistID: "-1", shown: [a, b, a])

        let stale = [
            (track: a, keys: Set(["-30", "first"])), (track: b, keys: Set(["-31"])),
            (track: a, keys: Set(["-30", "second"])),
        ]
        let shown = pending.applied(toPlaylistTracks: stale, playlistID: "-1")
        XCTAssertEqual(shown.map(\.name), ["B", "A"])
        XCTAssertTrue(pending.hasPendingTracks(playlistID: "-1"))
        XCTAssertEqual(
            pending.applied(toPlaylistTracks: [(b, ["-31"]), (a, ["-30"])], playlistID: "-1").map(\.name), ["B", "A"])
        XCTAssertFalse(pending.hasPendingTracks(playlistID: "-1"), "the library shows the removal")
    }

    /// A song removed from the library leaves every playlist in Music; Spotiglass shows that at once.
    /// Add a song to a playlist, then remove it from the library before MusicKit lists the
    /// addition: Music takes it out of the playlist, so Spotiglass doesn't keep showing it.
    func testALibraryRemovalEndsPendingPlaylistAdditions() {
        let pending = AppleMusicPendingLibraryEdits()
        let song = AppleMusicLibraryEditorTests.track(id: "506650076", name: "Disparate Youth")
        let reference = AppleMusicSongReference(itemID: "i.9", catalogID: "506650076", isInLibrary: true)
        pending.recordPlaylistAdditions([(song, reference)], route: .api, playlistID: "-1", shown: [])
        XCTAssertEqual(pending.applied(toPlaylistTracks: [], playlistID: "-1").map(\.id), ["506650076"])

        pending.recordRemovedSong(reference.matchKeys)

        XCTAssertEqual(pending.applied(toPlaylistTracks: [], playlistID: "-1"), [])
        XCTAssertFalse(pending.hasPendingTracks(playlistID: "-1"))
    }

    func testALibraryRemovalLeavesEveryPlaylist() {
        let pending = AppleMusicPendingLibraryEdits()
        pending.recordRemovedSong(["i.gone", "-30"])
        let gone = AppleMusicLibraryEditorTests.track(id: "-30", name: "Gone")
        let kept = AppleMusicLibraryEditorTests.track(id: "-31", name: "Kept")

        let shown = pending.applied(toPlaylistTracks: [(gone, ["-30"]), (kept, ["-31"])], playlistID: "-1")
        XCTAssertEqual(shown.map(\.id), ["-31"])
    }

    /// Adding a second copy of a song the playlist has: a stale read listing the first copy
    /// doesn't end the addition.
    func testASecondCopyOfASongStaysUntilTheLibraryListsBoth() {
        let pending = AppleMusicPendingLibraryEdits()
        let song = AppleMusicLibraryEditorTests.track(id: "506650076", name: "Disparate Youth")
        let reference = AppleMusicSongReference(itemID: "506650076", catalogID: "506650076", isInLibrary: true)
        let listed = (
            track: AppleMusicLibraryEditorTests.track(id: "-30", name: "Disparate Youth"),
            keys: Set(["-30", "506650076"])
        )
        pending.recordPlaylistAdditions([(song, reference)], route: .api, playlistID: "-1", shown: [listed.track])

        XCTAssertEqual(pending.applied(toPlaylistTracks: [listed], playlistID: "-1").map(\.id), ["-30", "506650076"])
        XCTAssertTrue(pending.hasPendingTracks(playlistID: "-1"))
        XCTAssertEqual(
            pending.applied(toPlaylistTracks: [listed, listed], playlistID: "-1").map(\.id), ["-30", "-30"])
        XCTAssertFalse(pending.hasPendingTracks(playlistID: "-1"))
    }

    /// Remove the only copy of a song, then add it back while MusicKit still lists the old copy:
    /// it shows once, and keeps showing once the library has the new copy.
    func testRemovingAndAddingASongBackShowsItOnce() {
        let pending = AppleMusicPendingLibraryEdits()
        let song = AppleMusicLibraryEditorTests.track(id: "-30", name: "Disparate Youth", artist: "Santigold")
        let listed = (track: song, keys: Set(["-30", AppleMusicPendingLibraryEdits.metadataKey(song)]))
        pending.recordPlaylistRemoval(at: [0], playlistID: "-1", shown: [song])
        XCTAssertEqual(pending.applied(toPlaylistTracks: [listed], playlistID: "-1").count, 0)

        // Added back from search, under its catalog ID.
        let catalog = AppleMusicLibraryEditorTests.track(id: "506650076", name: "Disparate Youth", artist: "Santigold")
        pending.recordPlaylistAdditions(
            [(catalog, AppleMusicSongReference(itemID: "506650076", catalogID: "506650076", isInLibrary: true))],
            route: .api, playlistID: "-1",
            shown: []
        )

        XCTAssertEqual(pending.applied(toPlaylistTracks: [listed], playlistID: "-1").map(\.id), ["-30"], "stale read")
        XCTAssertTrue(
            pending.hasPendingTracks(playlistID: "-1"), "a read with the removal only must still show the song (#393)")
        XCTAssertEqual(
            pending.applied(toPlaylistTracks: [], playlistID: "-1").map(\.id), ["506650076"],
            "the removal without the re-add")
        let synced = (
            track: AppleMusicLibraryEditorTests.track(id: "-31", name: "Disparate Youth", artist: "Santigold"),
            keys: Set(["-31", AppleMusicPendingLibraryEdits.metadataKey(song)])
        )
        XCTAssertEqual(
            pending.applied(toPlaylistTracks: [synced], playlistID: "-1").map(\.id), ["-31"], "the library has it again"
        )
    }

    /// The real case: a library song added to a new playlist, then MusicKit lists the playlist with
    /// the song under its persistent ID as a decimal. The addition must not show a second copy.
    func testAnAdditionEndsWhenThePlaylistListsTheSongUnderItsPersistentID() {
        let pending = AppleMusicPendingLibraryEdits()
        let reference = AppleMusicSongReference(
            itemID: "i.aJGomv4H36dmrrA", catalogID: "1710983273", cloudLibraryID: "i.aJGomv4H36dmrrA",
            musicAppPersistentID: "367911FB05FE6876", isInLibrary: true
        )
        pending.recordPlaylistAdditions(
            [
                (
                    AppleMusicLibraryEditorTests.track(id: "1710983273", name: "WHERE SHE GOES", artist: "Bad Bunny"),
                    reference
                )
            ], route: .api, playlistID: "p.new", shown: []
        )
        let listed = AppleMusicLibraryEditorTests.track(
            id: "3925188320065120374", name: "WHERE SHE GOES", artist: "Bad Bunny")

        XCTAssertEqual(reference.musicKitPersistentID, "3925188320065120374")
        XCTAssertEqual(
            pending.applied(toPlaylistTracks: [(listed, ["3925188320065120374"])], playlistID: "p.new").count, 1)
        XCTAssertFalse(pending.hasPendingTracks(playlistID: "p.new"))
    }

    /// A song the library lists under an ID nobody knew yet still ends the pending addition by
    /// its title and artist.
    func testAnAdditionEndsOnTitleAndArtistAsALastResort() {
        let pending = AppleMusicPendingLibraryEdits()
        let added = AppleMusicLibraryEditorTests.track(id: "699902614", name: "Computer Love")
        pending.recordPlaylistAdditions(
            [(added, AppleMusicSongReference(itemID: "699902614", catalogID: "699902614", isInLibrary: false))],
            route: .api, playlistID: "-1", shown: []
        )
        let listed = AppleMusicLibraryEditorTests.track(id: "-77", name: "Computer Love")

        let shown = pending.applied(
            toPlaylistTracks: [(listed, ["-77", AppleMusicPendingLibraryEdits.metadataKey(listed)])], playlistID: "-1")
        XCTAssertEqual(shown.map(\.id), ["-77"])
    }

    /// Two reads in flight: the newer one is applied first, the older one after it. The older
    /// read must not end the record and leave the next fresh read without the pending add.
    func testAnOlderReadFinishingLateDoesNotDropTheRecord() {
        let pending = AppleMusicPendingLibraryEdits()
        let a = AppleMusicLibraryEditorTests.track(id: "-30", name: "A")
        let b = AppleMusicLibraryEditorTests.track(id: "-31", name: "B")
        let c = AppleMusicLibraryEditorTests.track(id: "506650078", name: "C")
        pending.recordPlaylistRemoval(at: [0], playlistID: "-1", shown: [a, b])
        pending.recordPlaylistAdditions(
            [(c, AppleMusicSongReference(itemID: "506650078", catalogID: "506650078", isInLibrary: true))], route: .api,
            playlistID: "-1", shown: [b]
        )
        let rowA = (track: a, keys: Set(["-30"]))
        let rowB = (track: b, keys: Set(["-31"]))

        XCTAssertEqual(
            pending.applied(toPlaylistTracks: [rowB], playlistID: "-1").map(\.name), ["B", "C"], "the newer read")
        _ = pending.applied(toPlaylistTracks: [rowA, rowB], playlistID: "-1")
        XCTAssertEqual(
            pending.applied(toPlaylistTracks: [rowB], playlistID: "-1").map(\.name), ["B", "C"], "the next fresh read")
    }

    /// Two songs added at once to a playlist of 9,999 rows: a read cut at its 10,000-row limit
    /// lists only the first of them, which proves nothing about the second.
    func testAReadCutAtItsLimitKeepsTheRestOfABatchAdd() {
        let pending = AppleMusicPendingLibraryEdits()
        let base = (0..<9_999).map { AppleMusicLibraryEditorTests.track(id: "row-\($0)", name: "Row \($0)") }
        let a = AppleMusicLibraryEditorTests.track(id: "101", name: "A")
        let b = AppleMusicLibraryEditorTests.track(id: "102", name: "B")
        pending.recordPlaylistAdditions(
            [
                (a, AppleMusicSongReference(itemID: "101", catalogID: "101", isInLibrary: true)),
                (b, AppleMusicSongReference(itemID: "102", catalogID: "102", isInLibrary: true)),
            ], route: .api, playlistID: "-1", shown: base)
        // Both additions have arrived, but the caller caps its read at 10,000 rows.
        let capped = (base + [a]).map { (track: $0, keys: Set([$0.id])) }
        let result = pending.applied(toPlaylistTracks: capped, playlistID: "-1", isComplete: false)
        XCTAssertEqual(result.count, 10_001)
        XCTAssertEqual(result.suffix(2).map(\.name), ["A", "B"])
        XCTAssertTrue(pending.hasPendingTracks(playlistID: "-1"), "a capped read does not prove B is gone")
    }

    /// A read that started before the library caught up and finishes after a read that showed
    /// every edit still shows them.
    func testALateReadAfterTheLibraryCaughtUpKeepsTheEdits() {
        let pending = AppleMusicPendingLibraryEdits()
        let a = AppleMusicLibraryEditorTests.track(id: "101", name: "A")
        let b = AppleMusicLibraryEditorTests.track(id: "102", name: "B")
        pending.recordPlaylistRemoval(at: [0], playlistID: "-1", shown: [a, b])
        pending.recordPlaylistAdditions(
            [(a, AppleMusicSongReference(itemID: "101", catalogID: "101", isInLibrary: true))],
            route: .api, playlistID: "-1", shown: [b]
        )
        XCTAssertEqual(
            pending.applied(toPlaylistTracks: [(b, ["102"]), (a, ["101"])], playlistID: "-1").map(\.name), ["B", "A"])
        // Another read captured before the two edits completes after the caught-up read.
        XCTAssertEqual(
            pending.applied(toPlaylistTracks: [(a, ["101"]), (b, ["102"])], playlistID: "-1").map(\.name), ["B", "A"])
    }

    /// 20 adds and 20 removes in a 10,000-row playlist: the caught-up read is shown as it is.
    func testABigPlaylistWithManyEditsShowsACaughtUpReadAsItIs() {
        let pending = AppleMusicPendingLibraryEdits()
        let base = (0..<10_000).map { AppleMusicLibraryEditorTests.track(id: "row-\($0)", name: "Row \($0)") }
        var shown = base
        for i in 0..<20 {
            let added = AppleMusicLibraryEditorTests.track(id: "added-\(i)", name: "Added \(i)")
            pending.recordPlaylistAdditions(
                [(added, AppleMusicSongReference(itemID: added.id, isInLibrary: true))],
                route: .api, playlistID: "-1", shown: shown
            )
            shown.append(added)
            pending.recordPlaylistRemoval(at: [0], playlistID: "-1", shown: shown)
            shown.removeFirst()
        }
        let rows = shown.map { (track: $0, keys: Set([$0.id])) }
        let result = pending.applied(toPlaylistTracks: rows, playlistID: "-1")
        XCTAssertEqual(result.map(\.id), shown.map(\.id))
        XCTAssertFalse(pending.hasPendingTracks(playlistID: "-1"))
    }

    // MARK: - Review of #553

    /// A read showed every edit (the record settled), then I add another song within the minute
    /// the record stays. The new add must keep showing until the library lists it.
    func testAnEditRightAfterAReadShowedEveryEditKeepsShowing() {
        final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 0) }
        let clock = Clock()
        let pending = AppleMusicPendingLibraryEdits(now: { clock.now })
        let a = AppleMusicLibraryEditorTests.track(id: "-30", name: "A")
        let c = AppleMusicLibraryEditorTests.track(id: "-32", name: "C")
        let d = AppleMusicLibraryEditorTests.track(id: "506650079", name: "D")
        // C goes in through the Music app: the next read lists it.
        pending.recordPlaylistAdditions(
            [(c, AppleMusicSongReference(itemID: "-32", isInLibrary: true))], route: .musicApp, playlistID: "-1",
            shown: [a]
        )
        XCTAssertEqual(
            pending.applied(toPlaylistTracks: [(a, ["-30"]), (c, ["-32"])], playlistID: "-1").map(\.name), ["A", "C"])

        clock.now += 10
        // D goes in through the API: the library lists it half an hour later.
        pending.recordPlaylistAdditions(
            [(d, AppleMusicSongReference(itemID: "506650079", catalogID: "506650079", isInLibrary: true))],
            route: .api, playlistID: "-1", shown: [a, c]
        )
        XCTAssertTrue(
            pending.hasPendingTracks(playlistID: "-1"), "D is not in the library yet, so counts must apply it")

        clock.now += AppleMusicPendingLibraryEdits.settledGrace
        XCTAssertEqual(
            pending.applied(toPlaylistTracks: [(a, ["-30"]), (c, ["-32"])], playlistID: "-1").map(\.name),
            ["A", "C", "D"],
            "the add I made a minute ago"
        )
    }

    /// I add X through the API. On another device the first song is removed and D added, so
    /// the playlist has as many rows as my record expects. Removing D then must not hide C.
    func testAChangeElsewhereThatKeepsTheCountDoesNotMakeARemovalHideAnotherSong() {
        let pending = AppleMusicPendingLibraryEdits()
        let a = AppleMusicLibraryEditorTests.track(id: "-30", name: "A")
        let b = AppleMusicLibraryEditorTests.track(id: "-31", name: "B")
        let c = AppleMusicLibraryEditorTests.track(id: "-32", name: "C")
        let d = AppleMusicLibraryEditorTests.track(id: "-33", name: "D")
        let x = AppleMusicLibraryEditorTests.track(id: "506650079", name: "X")
        pending.recordPlaylistAdditions(
            [(x, AppleMusicSongReference(itemID: "506650079", catalogID: "506650079", isInLibrary: true))],
            route: .api, playlistID: "-1", shown: [a, b, c]
        )
        let row = { (track: MusicTrack) in (track: track, keys: Set([track.id])) }
        let shown = pending.applied(toPlaylistTracks: [row(b), row(c), row(d)], playlistID: "-1")
        XCTAssertEqual(shown.map(\.name), ["B", "C", "D", "X"])

        // I remove D where it is shown; the Music app takes it out at once.
        pending.recordPlaylistRemoval(at: [2], playlistID: "-1", shown: shown)

        XCTAssertEqual(
            pending.applied(toPlaylistTracks: [row(b), row(c)], playlistID: "-1").map(\.name), ["B", "C", "X"])
    }

    /// 20 adds through the API and 20 removals through the Music app in a 10,000-row playlist,
    /// then a song added on another device: a read that fits no step exactly.
    func testABigPlaylistWithEditsOnBothRoutesAndARowFromElsewhere() {
        let pending = AppleMusicPendingLibraryEdits()
        let base = (0..<10_000).map { AppleMusicLibraryEditorTests.track(id: "row-\($0)", name: "Row \($0)") }
        var shown = base
        for i in 0..<20 {
            let added = AppleMusicLibraryEditorTests.track(id: "added-\(i)", name: "Added \(i)")
            pending.recordPlaylistAdditions(
                [(added, AppleMusicSongReference(itemID: added.id, isInLibrary: true))],
                route: .api, playlistID: "-1", shown: shown
            )
            shown.append(added)
            pending.recordPlaylistRemoval(at: [0], playlistID: "-1", shown: shown)
            shown.removeFirst()
        }
        let elsewhere = AppleMusicLibraryEditorTests.track(id: "elsewhere", name: "Elsewhere")
        // The library has the removals (Music app, at once) but none of the API adds yet.
        let rows = ([elsewhere] + base.dropFirst(20)).map { (track: $0, keys: Set([$0.id])) }
        let result = pending.applied(toPlaylistTracks: rows, playlistID: "-1")
        XCTAssertEqual(result.count, 10_001)
        XCTAssertEqual(result.first?.id, "elsewhere", "the row added elsewhere stays where the read has it")
        XCTAssertEqual(result.suffix(20).map(\.id), (0..<20).map { "added-\($0)" }, "the adds on their way, in order")
    }

    /// Two songs added through the Music app in one edit: its script appends them one by one, so a
    /// read that overlaps it can list the first only. Each song shows once.
    func testAReadWithPartOfABatchAddShowsEachSongOnce() {
        let pending = AppleMusicPendingLibraryEdits()
        let a = AppleMusicLibraryEditorTests.track(id: "-30", name: "A")
        let b = AppleMusicLibraryEditorTests.track(id: "-31", name: "B")
        let c = AppleMusicLibraryEditorTests.track(id: "-32", name: "C")
        pending.recordPlaylistAdditions(
            [
                (a, AppleMusicSongReference(itemID: "-30", isInLibrary: true)),
                (c, AppleMusicSongReference(itemID: "-32", isInLibrary: true)),
            ], route: .musicApp, playlistID: "-1", shown: [b])

        let read = [(track: b, keys: Set(["-31"])), (track: a, keys: Set(["-30"]))]
        XCTAssertEqual(pending.applied(toPlaylistTracks: read, playlistID: "-1").map(\.name), ["B", "A", "C"])
    }

    // MARK: - Third review of #553

    /// A 10,000-row playlist: 30 songs added one by one through the API, then 300 rows removed in
    /// one multi-select. A read with the removal in shows the rest.
    func testABigMultiSelectRemovalWithManyPendingAdds() {
        let pending = AppleMusicPendingLibraryEdits()
        let base = (0..<10_000).map { AppleMusicLibraryEditorTests.track(id: "row-\($0)", name: "Row \($0)") }
        let rows = { (tracks: [MusicTrack]) in tracks.map { (track: $0, keys: Set([$0.id])) } }
        for i in 0..<30 {
            let shown = pending.applied(toPlaylistTracks: rows(base), playlistID: "-1")
            let added = AppleMusicLibraryEditorTests.track(id: "added-\(i)", name: "Added \(i)")
            pending.recordPlaylistAdditions(
                [(added, AppleMusicSongReference(itemID: added.id, catalogID: added.id, isInLibrary: true))],
                route: .api, playlistID: "-1", shown: shown.isEmpty ? base : shown
            )
        }
        let shown = pending.applied(toPlaylistTracks: rows(base), playlistID: "-1")
        XCTAssertEqual(shown.count, 10_030)
        pending.recordPlaylistRemoval(at: Array(0..<300), playlistID: "-1", shown: shown)

        let result = pending.applied(toPlaylistTracks: rows(Array(base.dropFirst(300))), playlistID: "-1")
        XCTAssertEqual(result.count, 9_730)
    }

    // MARK: - #686

    private final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 0) }

    private static func row(_ track: MusicTrack) -> (track: MusicTrack, keys: Set<String>) {
        (track: track, keys: Set([track.id]))
    }

    /// [B]: I add C through the Music app and D through the API (on its way from the cloud). A
    /// read lists C; then C is removed on another device and every later read lists only B.
    private func removedElsewhereSetUp() -> (
        pending: AppleMusicPendingLibraryEdits, clock: Clock, b: MusicTrack, c: MusicTrack, d: MusicTrack
    ) {
        let clock = Clock()
        let pending = AppleMusicPendingLibraryEdits(now: { clock.now })
        let b = AppleMusicLibraryEditorTests.track(id: "-31", name: "B")
        let c = AppleMusicLibraryEditorTests.track(id: "-32", name: "C")
        let d = AppleMusicLibraryEditorTests.track(id: "506650079", name: "D")
        pending.recordPlaylistAdditions(
            [(c, AppleMusicSongReference(itemID: "-32", isInLibrary: true))], route: .musicApp, playlistID: "-1",
            shown: [b])
        pending.recordPlaylistAdditions(
            [(d, AppleMusicSongReference(itemID: "506650079", catalogID: "506650079", isInLibrary: true))],
            route: .api, playlistID: "-1", shown: [b, c])
        return (pending, clock, b, c, d)
    }

    func testACopyRemovedOnAnotherDeviceAfterAReadListedItGoes() {
        let (pending, clock, b, c, d) = removedElsewhereSetUp()
        let read = { (tracks: [MusicTrack]) in
            pending.applied(toPlaylistTracks: tracks.map(Self.row), playlistID: "-1", startedAt: clock.now)
                .map(\.name)
        }
        XCTAssertEqual(read([b, c]), ["B", "C", "D"])

        clock.now += 1
        XCTAssertEqual(read([b]), ["B", "D"], "C was removed on another device")
        clock.now += 1
        XCTAssertEqual(read([b]), ["B", "D"], "and stays gone")

        // D arrives from the cloud: nothing is left to lay over the reads.
        clock.now += 1
        XCTAssertEqual(read([b, d]), ["B", "D"])
        XCTAssertFalse(pending.hasPendingTracks(playlistID: "-1"))
    }

    /// A read that began before the one that listed C doesn't have C yet, however late it
    /// finishes: C stays.
    func testAReadThatBeganBeforeACopyWasListedKeepsIt() {
        let (pending, clock, b, c, _) = removedElsewhereSetUp()
        let began = clock.now
        clock.now += 1
        _ = pending.applied(toPlaylistTracks: [Self.row(b), Self.row(c)], playlistID: "-1", startedAt: clock.now)

        clock.now += AppleMusicPendingLibraryEdits.settledGrace + 1
        XCTAssertEqual(
            pending.applied(toPlaylistTracks: [Self.row(b)], playlistID: "-1", startedAt: began).map(\.name),
            ["B", "C", "D"])
        XCTAssertEqual(
            pending.applied(toPlaylistTracks: [Self.row(b), Self.row(c)], playlistID: "-1", startedAt: clock.now)
                .map(\.name),
            ["B", "C", "D"], "C is still there")
    }

    /// Opening the playlist shows the read kept from earlier at once, while a fresh read runs. It
    /// may be from before the one that listed C, so it doesn't make C go.
    func testAKeptReadDoesNotTakeACopyForRemoved() {
        let (pending, clock, b, c, _) = removedElsewhereSetUp()
        _ = pending.applied(toPlaylistTracks: [Self.row(b), Self.row(c)], playlistID: "-1", startedAt: clock.now)

        clock.now += 1
        XCTAssertEqual(
            pending.applied(toPlaylistTracks: [Self.row(b)], playlistID: "-1", startedAt: nil).map(\.name),
            ["B", "C", "D"])
    }

    /// A read that stopped at its limit proves nothing about the rows past it.
    func testAReadCutAtItsLimitDoesNotTakeACopyForRemoved() {
        let (pending, clock, b, c, _) = removedElsewhereSetUp()
        _ = pending.applied(toPlaylistTracks: [Self.row(b), Self.row(c)], playlistID: "-1", startedAt: clock.now)

        clock.now += 1
        XCTAssertEqual(
            pending.applied(toPlaylistTracks: [Self.row(b)], playlistID: "-1", isComplete: false, startedAt: clock.now)
                .map(\.name),
            ["B", "C", "D"])
    }

    /// [C, B]: I add another C, a read lists both, then mine is removed on another device. The C
    /// that was there before keeps its row, so mine goes.
    func testACopyOfASongThePlaylistAlreadyHadGoes() {
        let clock = Clock()
        let pending = AppleMusicPendingLibraryEdits(now: { clock.now })
        let b = AppleMusicLibraryEditorTests.track(id: "-31", name: "B")
        let c = AppleMusicLibraryEditorTests.track(id: "-32", name: "C")
        let d = AppleMusicLibraryEditorTests.track(id: "506650079", name: "D")
        let read = { (tracks: [MusicTrack]) in
            pending.applied(toPlaylistTracks: tracks.map(Self.row), playlistID: "-1", startedAt: clock.now)
                .map(\.name)
        }
        pending.recordPlaylistAdditions(
            [(c, AppleMusicSongReference(itemID: "-32", isInLibrary: true))], route: .musicApp, playlistID: "-1",
            shown: [c, b])
        pending.recordPlaylistAdditions(
            [(d, AppleMusicSongReference(itemID: "506650079", catalogID: "506650079", isInLibrary: true))],
            route: .api, playlistID: "-1", shown: [c, b, c])
        XCTAssertEqual(read([c, b, c]), ["C", "B", "C", "D"])

        clock.now += 1
        XCTAssertEqual(read([c, b]), ["C", "B", "D"])
    }

    /// Since #681 a copy a read listed among the rows is placed there when I edit from that
    /// read. Removed on another device, it goes too.
    func testAPlacedCopyRemovedOnAnotherDeviceGoes() {
        let clock = Clock()
        let pending = AppleMusicPendingLibraryEdits(now: { clock.now })
        let a = AppleMusicLibraryEditorTests.track(id: "-30", name: "A")
        let b = AppleMusicLibraryEditorTests.track(id: "-31", name: "B")
        let c = AppleMusicLibraryEditorTests.track(id: "-32", name: "C")
        let d = AppleMusicLibraryEditorTests.track(id: "506650079", name: "D")
        let read = { (tracks: [MusicTrack]) in
            pending.applied(toPlaylistTracks: tracks.map(Self.row), playlistID: "-1", startedAt: clock.now)
        }
        pending.recordPlaylistAdditions(
            [(c, AppleMusicSongReference(itemID: "-32", isInLibrary: true))], route: .musicApp, playlistID: "-1",
            shown: [a, b])
        // The library lists C between A and B, and I add D from what the browser shows.
        let shown = read([a, c, b])
        XCTAssertEqual(shown.map(\.name), ["A", "C", "B"])
        pending.recordPlaylistAdditions(
            [(d, AppleMusicSongReference(itemID: "506650079", catalogID: "506650079", isInLibrary: true))],
            route: .api, playlistID: "-1", shown: shown)
        clock.now += 1
        XCTAssertEqual(read([a, c, b]).map(\.name), ["A", "C", "B", "D"])

        clock.now += 1
        XCTAssertEqual(read([a, b]).map(\.name), ["A", "B", "D"])
    }

    func testEntriesExpire() {
        final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 0) }
        let clock = Clock()
        let pending = AppleMusicPendingLibraryEdits(now: { clock.now })
        pending.recordRenamedPlaylist("-1", name: "New")
        XCTAssertEqual(pending.renamedName(for: "-1"), "New")
        clock.now = clock.now.addingTimeInterval(AppleMusicPendingLibraryEdits.maxAge + 1)
        XCTAssertNil(pending.renamedName(for: "-1"))
    }
}

// MARK: - Music app scripts

final class MusicAppScriptsTests: XCTestCase {
    func testQuotingKeepsTitlesInsideTheString() {
        XCTAssertEqual(MusicAppScripts.quoted(#"Say "hi" \ bye"#), #""Say \"hi\" \\ bye""#)
    }

    func testRemoveFromLibraryLooksEverythingUpBeforeDeleting() throws {
        let script = MusicAppScripts.removeFromLibrary([
            .persistentID("367911FB05FE6876"),
            .metadata(name: "Computer Love", artist: "Kraftwerk", album: "Computer World (Remastered)"),
        ])

        XCTAssertTrue(script.contains(#"every track of lib whose persistent ID is "367911FB05FE6876""#))
        XCTAssertTrue(
            script.contains(
                #"name is "Computer Love" and artist is "Kraftwerk" and album is "Computer World (Remastered)""#))
        // Two copies of a song are the song's own error, never "Two playlists have this name".
        XCTAssertTrue(script.contains("error \"ambiguous\" number 9004"))
        XCTAssertFalse(script.contains("number 9002"))
        XCTAssertEqual(
            AppleMusicLibraryEditError.ambiguousSong.localizedDescription,
            SpotiglassL10n.string("appleMusic.edit.error.ambiguousSong")
        )
        let lastLookup = try XCTUnwrap(script.range(of: "set end of targets", options: .backwards))
        let firstDelete = try XCTUnwrap(script.range(of: "delete target"))
        XCTAssertLessThan(lastLookup.lowerBound, firstDelete.lowerBound)
    }

    func testPlaylistRemovalsRunFromTheLastPositionToTheFirst() throws {
        let script = MusicAppScripts.removeFromPlaylist(
            .persistentID("FE82FB07F4D3B511"),
            removals: [
                MusicAppPlaylistRemoval(track: .persistentID("A"), positions: [0, 4]),
                MusicAppPlaylistRemoval(track: .persistentID("B"), positions: [2]),
            ])

        let indexes = script.components(separatedBy: "\n")
            .filter { $0.hasPrefix("set t to track ") }
            .map {
                $0.replacingOccurrences(of: "set t to track ", with: "").replacingOccurrences(of: " of pl", with: "")
            }
        XCTAssertEqual(indexes, ["5", "3", "1"])
        XCTAssertTrue(script.contains(#"every user playlist whose persistent ID is "FE82FB07F4D3B511""#))
        XCTAssertTrue(script.contains("if smart of pl then error"))
    }

    /// One of the songs is already gone: nothing may be deleted before every occurrence is found.
    func testPlaylistRemovalFindsEveryOccurrenceBeforeDeletingAny() throws {
        let script = MusicAppScripts.removeFromPlaylist(
            .persistentID("FE82FB07F4D3B511"),
            removals: [
                MusicAppPlaylistRemoval(track: .persistentID("A"), positions: [0]),
                MusicAppPlaylistRemoval(track: .persistentID("C"), positions: [2]),
            ])

        let lastLookup = try XCTUnwrap(script.range(of: "set end of targetIDs", options: .backwards))
        let firstDelete = try XCTUnwrap(script.range(of: "delete "))
        XCTAssertLessThan(lastLookup.lowerBound, firstDelete.lowerBound)
        XCTAssertEqual(
            script.components(separatedBy: "if picked is missing value then error \"not found\" number 9001").count - 1,
            2)
        XCTAssertTrue(script.contains("delete (every track of pl whose id is (contents of targetID))"))
        XCTAssertTrue(
            script.contains("targetIDs does not contain (id of candidate)"), "two removals never pick the same entry")
    }

    func testRenameAndDeleteScripts() {
        XCTAssertTrue(
            MusicAppScripts.renamePlaylist(.name("Spotiglass test"), to: "New").contains(#"set name of pl to "New""#))
        XCTAssertTrue(
            MusicAppScripts.deletePlaylist(.name("Spotiglass test")).contains(#"whose name is "Spotiglass test""#))
    }

    func testScriptErrorsMapToCalmMessages() {
        XCTAssertEqual(MusicAppScripts.editError(forScriptErrorNumber: 9001), .notInMusicYet)
        XCTAssertEqual(MusicAppScripts.editError(forScriptErrorNumber: 9002), .ambiguousPlaylist)
        XCTAssertEqual(MusicAppScripts.editError(forScriptErrorNumber: 9003), .notEditable)
        XCTAssertEqual(MusicAppScripts.editError(forScriptErrorNumber: 9004), .ambiguousSong)
        XCTAssertEqual(MusicAppScripts.editError(forScriptErrorNumber: -1743), .musicControlDenied)
        XCTAssertEqual(MusicAppScripts.editError(forScriptErrorNumber: -600), .musicUnavailable)
        XCTAssertEqual(MusicAppScripts.editError(forScriptErrorNumber: -2700), .requestFailed)
    }

    func testScriptingSkipsEmptyEdits() async throws {
        let runner = RecordingScriptRunner()
        let scripting = MusicAppLibraryScripting(runner: runner)
        try await scripting.removeFromLibrary([])
        try await scripting.removeFromPlaylist(
            .name("x"), removals: [MusicAppPlaylistRemoval(track: .persistentID("A"), positions: [])])
        try await scripting.deletePlaylist(.name("x"))
        XCTAssertEqual(runner.scripts.count, 1)
    }
}

// MARK: - Apple Music API requests

final class AppleMusicCloudRequestsTests: XCTestCase {
    /// A `next` from the API is resolved against api.music.apple.com, and `MusicDataRequest` signs
    /// whatever it gets with the user's tokens. An absolute or `//host` link used to replace the
    /// host (#601); now it is refused before anything is sent.
    func testANextLinkOffTheAPIHostIsRefused() throws {
        XCTAssertThrowsError(try AppleMusicCloudRequests.get("https://example.org/collect"))
        XCTAssertThrowsError(try AppleMusicCloudRequests.get("//example.org/collect?offset=100"))
        XCTAssertThrowsError(try AppleMusicCloudRequests.get("http://api.music.apple.com/v1/me/library/songs"))
        XCTAssertThrowsError(try AppleMusicCloudRequests.get("https://api.music.apple.com:8443/v1/me/library/songs"))

        let next = try AppleMusicCloudRequests.get("/v1/me/library/playlists?offset=100")
        XCTAssertEqual(next.url?.absoluteString, "https://api.music.apple.com/v1/me/library/playlists?offset=100")
        let absolute = try AppleMusicCloudRequests.get("https://API.music.apple.com/v1/me/library/songs?offset=25")
        XCTAssertEqual(absolute.url?.host?.lowercased(), "api.music.apple.com")
    }

    /// The editable-playlists read follows `next`; one pointing elsewhere ends it with a failed
    /// request and nothing goes to the other host.
    func testEditablePlaylistsStopAtANextLinkOffTheAPIHost() async throws {
        let sent = OSAllocatedUnfairLock(initialState: [URLRequest]())
        let cloud = MusicDataRequestCloudLibrary { request in
            sent.withLock { $0.append(request) }
            return Data(#"{"data":[],"next":"https://example.org/collect"}"#.utf8)
        }
        do {
            _ = try await cloud.editablePlaylists()
            XCTFail("expected the foreign next link to fail the read")
        } catch {
            XCTAssertEqual(error as? AppleMusicLibraryEditError, .requestFailed)
        }
        XCTAssertEqual(sent.withLock { $0.map { $0.url?.host } }, ["api.music.apple.com"])
    }

    /// The API's own shape for a library playlist (#1178): the description under
    /// `attributes.description.standard`, on every page of the list; a playlist without one has
    /// none, not an empty text.
    func testPlaylistTextsReadTheDescriptionOfEveryPage() async throws {
        let sent = OSAllocatedUnfairLock(initialState: [URLRequest]())
        let cloud = MusicDataRequestCloudLibrary { request in
            sent.withLock { $0.append(request) }
            if request.url?.query?.contains("offset=100") == true {
                return Data(
                    #"{"data":[{"id":"p.B","type":"library-playlists","attributes":{"name":"Gym","description":{"standard":"  "}}}]}"#
                        .utf8)
            }
            return Data(
                #"{"data":[{"id":"p.A","type":"library-playlists","attributes":{"name":"Road Trip","canEdit":true,"description":{"standard":"Songs for the A1 to Geneva."},"playParams":{"id":"p.A","kind":"playlist","isLibrary":true}}}],"next":"/v1/me/library/playlists?offset=100"}"#
                    .utf8)
        }

        let texts = try await cloud.playlistTexts()

        XCTAssertEqual(
            texts,
            [
                AppleMusicCloudPlaylistText(
                    id: "p.A", name: "Road Trip", description: "Songs for the A1 to Geneva."),
                AppleMusicCloudPlaylistText(id: "p.B", name: "Gym", description: nil),
            ])
        XCTAssertEqual(
            sent.withLock { $0.map { $0.url?.path } }, ["/v1/me/library/playlists", "/v1/me/library/playlists"])
    }

    /// One playlist by its cloud ID (#1178): `GET /v1/me/library/playlists/{id}`, the same shape
    /// as the list; a 404 (deleted since) is no playlist, not a failure.
    func testPlaylistTextReadsOnePlaylist() async throws {
        let sent = OSAllocatedUnfairLock(initialState: [URLRequest]())
        let cloud = MusicDataRequestCloudLibrary { request in
            sent.withLock { $0.append(request) }
            return Data(
                #"{"data":[{"id":"p.A","type":"library-playlists","attributes":{"name":"Road Trip","canEdit":true,"description":{"standard":"Songs for the A1."}}}]}"#
                    .utf8)
        }

        let text = try await cloud.playlistText(cloudPlaylistID: "p.A")

        XCTAssertEqual(
            text,
            AppleMusicCloudPlaylistText(id: "p.A", name: "Road Trip", description: "Songs for the A1."))
        XCTAssertEqual(sent.withLock { $0.map { $0.url?.path } }, ["/v1/me/library/playlists/p.A"])

        let gone = MusicDataRequestCloudLibrary { _ in throw AppleMusicLibraryEditError.notFound }
        let missing = try await gone.playlistText(cloudPlaylistID: "p.A")
        XCTAssertNil(missing)
    }

    func testAddToLibraryNamesSongsAndAlbums() throws {
        let request = try XCTUnwrap(AppleMusicCloudRequests.addToLibrary(songs: ["1", "2"], albums: ["3"]))
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(
            request.url?.absoluteString,
            "https://api.music.apple.com/v1/me/library?ids%5Bsongs%5D=1,2&ids%5Balbums%5D=3")
        XCTAssertNil(AppleMusicCloudRequests.addToLibrary(songs: [], albums: []))
    }

    func testCreatePlaylistAndAddTracksBodies() throws {
        let create = AppleMusicCloudRequests.createPlaylist(name: "Spotiglass test")
        XCTAssertEqual(create.url?.path, "/v1/me/library/playlists")
        XCTAssertEqual(
            String(decoding: try XCTUnwrap(create.httpBody), as: UTF8.self),
            #"{"attributes":{"description":"","name":"Spotiglass test"}}"#)

        let add = AppleMusicCloudRequests.addToPlaylist(
            cloudPlaylistID: "p.3VKWkReubWBYJJ7",
            songs: [
                AppleMusicCloudSong(id: "506650076", kind: .catalog),
                AppleMusicCloudSong(id: "i.9", kind: .library),
            ])
        XCTAssertEqual(add.url?.path, "/v1/me/library/playlists/p.3VKWkReubWBYJJ7/tracks")
        XCTAssertEqual(
            String(decoding: try XCTUnwrap(add.httpBody), as: UTF8.self),
            #"{"data":[{"id":"506650076","type":"songs"},{"id":"i.9","type":"library-songs"}]}"#)
    }

    func testRatingsPutAndDelete() throws {
        let love = AppleMusicCloudRequests.rating(.love, songID: "699902614", isLibraryID: false)
        XCTAssertEqual(love.httpMethod, "PUT")
        XCTAssertEqual(love.url?.path, "/v1/me/ratings/songs/699902614")
        XCTAssertEqual(
            String(decoding: try XCTUnwrap(love.httpBody), as: UTF8.self),
            #"{"attributes":{"value":1},"type":"rating"}"#)

        let clear = AppleMusicCloudRequests.rating(nil, songID: "i.9", isLibraryID: true)
        XCTAssertEqual(clear.httpMethod, "DELETE")
        XCTAssertEqual(clear.url?.path, "/v1/me/ratings/library-songs/i.9")
        XCTAssertNil(clear.httpBody)
    }

    func testRatingsReadNamesLibraryOrCatalogSongs() {
        let library = AppleMusicCloudRequests.ratings(songIDs: ["i.1", "i.2"], isLibraryID: true)
        XCTAssertEqual(library.httpMethod, "GET")
        XCTAssertEqual(
            library.url?.absoluteString, "https://api.music.apple.com/v1/me/ratings/library-songs?ids=i.1,i.2")
        let catalog = AppleMusicCloudRequests.ratings(songIDs: ["699902614"], isLibraryID: false)
        XCTAssertEqual(catalog.url?.absoluteString, "https://api.music.apple.com/v1/me/ratings/songs?ids=699902614")
    }

    /// The answers a real ratings read gave (#1268): only rated songs come back, and a batch with
    /// none rated answers 404. Asked in batches of ``AppleMusicCloudRequests/maxRatingIDs``.
    func testLovedSongIDsAreReadInBatchesAndA404MeansNoneRated() async throws {
        let paths = PathRecorder()
        let library = MusicDataRequestCloudLibrary { request in
            let url = request.url?.absoluteString ?? ""
            paths.append(url)
            if url.contains("/songs?") { throw AppleMusicLibraryEditError.notFound }
            if url.contains("i.0,") {
                return Data(
                    #"{"data":[{"id":"i.0","type":"ratings","attributes":{"value":1}},{"id":"i.1","type":"ratings","attributes":{"value":-1}}]}"#
                        .utf8)
            }
            return Data(#"{"data":[{"id":"i.25","type":"ratings","attributes":{"value":1}}]}"#.utf8)
        }
        let ids = (0..<26).map { "i.\($0)" }

        let loved = try await library.lovedSongIDs(libraryIDs: ids, catalogIDs: ["699902614"])

        XCTAssertEqual(loved, ["i.0", "i.25"], "a dislike isn't a like")
        let base = "https://api.music.apple.com/v1/me/ratings/"
        let firstBatch = ids.prefix(AppleMusicCloudRequests.maxRatingIDs).joined(separator: ",")
        XCTAssertEqual(
            paths.values.sorted(),
            [base + "library-songs?ids=" + firstBatch, base + "library-songs?ids=i.25", base + "songs?ids=699902614"])
        let none = try await library.lovedSongIDs(libraryIDs: [], catalogIDs: [])
        XCTAssertEqual(none, [])
        XCTAssertEqual(paths.values.count, 3, "nothing asked about no songs")
    }

    /// The first page of Liked Songs waits for four ratings requests while Favourite Songs has to
    /// be found (#1291): they run together, and a longer list has no more than that running.
    func testRatingsAreReadFourRequestsAtATime() async throws {
        let atOnce = MusicDataRequestCloudLibrary.ratingReadsAtOnce
        let meeting = RequestMeeting(size: atOnce)
        let library = MusicDataRequestCloudLibrary { _ in
            // Answers only once four requests are out together: one after another would never end.
            await meeting.arrive()
            await meeting.leave()
            return Data(#"{"data":[]}"#.utf8)
        }
        let ids = (0..<(AppleMusicCloudRequests.maxRatingIDs * atOnce * 2)).map { "i.\($0)" }

        _ = try await library.lovedSongIDs(libraryIDs: ids, catalogIDs: [])

        let (arrived, mostAtOnce) = await (meeting.arrived, meeting.mostAtOnce)
        XCTAssertEqual(arrived, atOnce * 2)
        XCTAssertEqual(mostAtOnce, atOnce)
    }

    /// The real library's playlists, trimmed: Favourite Songs (no description) comes before Apple's
    /// mix (with one), and the editable ones are left out.
    func testReadOnlyPlaylistsPutTheOnesWithoutADescriptionFirst() async throws {
        let library = MusicDataRequestCloudLibrary { request in
            if request.url?.query?.contains("offset=100") == true {
                return Data(
                    #"{"data":[{"id":"p.xYUMXrPzza","attributes":{"name":"Lieblingstitel","canEdit":false}}]}"#.utf8)
            }
            return Data(
                #"{"next":"/v1/me/library/playlists?offset=100","data":[{"id":"p.YJXV7dEIe7gZkkd","attributes":{"name":"My music mix","canEdit":false,"description":{"standard":"Songs you love"}}},{"id":"p.YJXV4Rbie7gZkkd","attributes":{"name":"Italian","canEdit":true,"description":{"standard":""}}}]}"#
                    .utf8)
        }

        let ids = try await library.readOnlyPlaylistIDs()

        XCTAssertEqual(ids, ["p.xYUMXrPzza", "p.YJXV7dEIe7gZkkd"])
    }

    /// The 201 body a real create returned, trimmed.
    func testCreatedPlaylistIDComesFromTheResponse() async throws {
        let library = MusicDataRequestCloudLibrary { _ in
            Data(
                #"{"data":[{"id":"p.2P6WZ1KcVElPee9","type":"library-playlists","attributes":{"canEdit":true,"name":"Spotiglass test"}}]}"#
                    .utf8)
        }
        let id = try await library.createPlaylist(name: "Spotiglass test", songs: [])
        XCTAssertEqual(id, "p.2P6WZ1KcVElPee9")
    }

    func testEditablePlaylistsFollowPagesAndSkipReadOnlyOnes() async throws {
        let paths = PathRecorder()
        let library = MusicDataRequestCloudLibrary { request in
            paths.append(request.url?.absoluteString ?? "")
            if request.url?.query?.contains("offset=100") == true {
                return Data(#"{"data":[{"id":"p.c","attributes":{"name":"C","canEdit":true}}]}"#.utf8)
            }
            return Data(
                #"{"next":"/v1/me/library/playlists?offset=100","data":[{"id":"p.a","attributes":{"name":"A","canEdit":true}},{"id":"p.b","attributes":{"name":"Apple's","canEdit":false}}]}"#
                    .utf8)
        }

        let playlists = try await library.editablePlaylists()

        XCTAssertEqual(
            playlists, [AppleMusicCloudPlaylist(id: "p.a", name: "A"), AppleMusicCloudPlaylist(id: "p.c", name: "C")])
        XCTAssertEqual(
            paths.values,
            [
                "https://api.music.apple.com/v1/me/library/playlists?limit=100",
                "https://api.music.apple.com/v1/me/library/playlists?offset=100",
            ])
    }

    func testANewEmptyPlaylistReadsAsNoTracks() async throws {
        // Apple Music answers 404 for the tracks of a playlist that has none.
        let library = MusicDataRequestCloudLibrary { _ in throw AppleMusicLibraryEditError.notFound }
        let tracks = try await library.playlistTracks(cloudPlaylistID: "p.new")
        XCTAssertEqual(tracks.count, 0)
    }

    /// A timeout, 401 or 5xx on the first page used to read as a new, empty playlist (#595).
    func testAFailedFirstTrackReadIsAFailureNotAnEmptyPlaylist() async {
        let library = MusicDataRequestCloudLibrary { _ in throw AppleMusicLibraryEditError.requestFailed }
        await assertThrowsEditError(.requestFailed) {
            _ = try await library.playlistTracks(cloudPlaylistID: "p.mine")
        }
    }
}

// MARK: - The provider

final class AppleMusicBrowsingProviderLibraryEditTests: XCTestCase {
    /// Every edit fails with Apple Music's own error, never the protocol's `SpotifyAPIError`
    /// default, so it is neither shown nor handled as a Spotify error.
    func testEditsReportAppleMusicsOwnErrors() async {
        let editor = AppleMusicLibraryEditor(
            lookup: MockLibraryLookup(),
            cloud: MockCloudLibrary(),
            musicApp: MockMusicApp(),
            pending: AppleMusicPendingLibraryEdits(),
            songReferences: AppleMusicSongReferenceRegistry()
        )
        let provider = AppleMusicBrowsingProvider(editor: editor)
        let edits: [(String, () async throws -> Void)] = [
            ("add non-song", { try await provider.addTracksToPlaylist(playlistID: "p.1", uris: ["spotify:track:1"]) }),
            (
                "remove non-song",
                { try await provider.removeTracksFromPlaylist(playlistID: "p.1", items: [], snapshotID: nil) }
            ),
            ("unlike unnameable", { try await provider.removeSavedTracks(ids: ["-1"]) }),
        ]
        for (name, edit) in edits {
            do {
                try await edit()
                XCTFail("\(name): expected an error")
            } catch {
                XCTAssertTrue(error is AppleMusicLibraryEditError, name)
                XCTAssertFalse(error is SpotifyAPIError, name)
            }
        }
    }

    func testProviderOffersEveryOptionalEdit() {
        XCTAssertEqual(AppleMusicBrowsingProvider().supportedLibraryEdits, .all)
    }

    func testSongURIsCarryTheirID() {
        XCTAssertEqual(AppleMusicItemMapping.songID(fromURI: "applemusic:song:i.9"), "i.9")
        XCTAssertNil(AppleMusicItemMapping.songID(fromURI: "applemusic:album:1"))
        XCTAssertNil(AppleMusicItemMapping.songID(fromURI: "applemusic:song:"))
    }
}

// MARK: - Mocks

func assertThrowsEditError(
    _ expected: AppleMusicLibraryEditError,
    file: StaticString = #filePath,
    line: UInt = #line,
    _ body: () async throws -> Void
) async {
    do {
        try await body()
        XCTFail("expected \(expected)", file: file, line: line)
    } catch {
        XCTAssertEqual(error as? AppleMusicLibraryEditError, expected, file: file, line: line)
    }
}

final class PathRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []
    var values: [String] { lock.withLock { recorded } }
    func append(_ value: String) { lock.withLock { recorded.append(value) } }
}

final class MockLibraryLookup: AppleMusicLibraryLookup, @unchecked Sendable {
    var songsByID: [String: AppleMusicSongReference] = [:]
    var catalogTracksByID: [String: MusicTrack] = [:]
    var albumsByID: [String: AppleMusicAlbumReference] = [:]
    var playlistsByID: [String: AppleMusicPlaylistReference] = [:]

    func songs(ids: [String]) async throws -> [AppleMusicSongReference] {
        ids.map { id in
            songsByID[id]
                ?? AppleMusicSongReference(
                    itemID: id,
                    catalogID: MusicKitLibraryLookup.isCatalogID(id) ? id : nil,
                    isInLibrary: false
                )
        }
    }

    /// Thrown by the catalog read while set.
    var catalogTracksError: Error?

    func catalogTracks(ids: [String]) async throws -> [MusicTrack] {
        if let catalogTracksError { throw catalogTracksError }
        return ids.compactMap { catalogTracksByID[$0] }
    }

    var catalogAlbumTracksByID: [String: [MusicTrack]] = [:]
    func catalogAlbumTracks(albumIDs: [String]) async throws -> [CatalogAlbumTracks] {
        albumIDs.compactMap { id in catalogAlbumTracksByID[id].map { CatalogAlbumTracks(albumID: id, tracks: $0) } }
    }

    func albums(ids: [String]) async throws -> [AppleMusicAlbumReference] {
        ids.map {
            albumsByID[$0] ?? AppleMusicAlbumReference(itemID: $0, catalogID: $0, isInLibrary: false, librarySongs: [])
        }
    }

    func playlist(id: String) async throws -> AppleMusicPlaylistReference? {
        playlistsByID[id]
    }

    /// Library entries by the persistent ID (MusicKit's signed form) they carry.
    var libraryIdentitiesByPersistentID: [String: AppleMusicSongIdentity] = [:]
    /// Songs looked up one at a time by their library entry.
    var libraryIdentityLookups = 0
    /// An album that holds these songs, for taking them out of the library the one way left:
    /// removing their album (an unlike leaves the library alone, #1268).
    func albumHolding(_ songIDs: [String]) -> String {
        let id = "album of \(songIDs.joined(separator: ","))"
        albumsByID[id] = AppleMusicAlbumReference(
            itemID: id, catalogID: nil, isInLibrary: true, librarySongs: songIDs.compactMap { songsByID[$0] })
        return id
    }

    func libraryIdentity(of reference: AppleMusicSongReference) async throws -> AppleMusicSongIdentity? {
        libraryIdentityLookups += 1
        return reference.musicKitPersistentID.flatMap { libraryIdentitiesByPersistentID[$0] }
    }
}

final class MockCloudLibrary: AppleMusicCloudLibrary, @unchecked Sendable {
    var calls: [String] = []
    var createdPlaylistID = "p.created"
    var playlists: [AppleMusicCloudPlaylist] = []
    var ratingError: Error?

    var addError: Error?
    /// Runs once at the start of the next `addToLibrary`, for what happens meanwhile.
    var whileAdding: (() async -> Void)?

    func addToLibrary(songCatalogIDs: [String], albumCatalogIDs: [String]) async throws {
        if let step = whileAdding {
            whileAdding = nil
            await step()
        }
        if let addError { throw addError }
        calls.append(
            "addToLibrary(songs:\(songCatalogIDs.joined(separator: ",")) albums:\(albumCatalogIDs.joined(separator: ",")))"
        )
    }

    var createError: Error?

    func createPlaylist(name: String, songs: [AppleMusicCloudSong]) async throws -> String {
        if let createError { throw createError }
        let list = songs.isEmpty ? "" : ",[\(songs.map { "\($0.kind.rawValue):\($0.id)" }.joined(separator: ","))]"
        calls.append("createPlaylist(\(name)\(list))")
        return createdPlaylistID
    }

    func addToPlaylist(cloudPlaylistID: String, songs: [AppleMusicCloudSong]) async throws {
        calls.append(
            "addToPlaylist(\(cloudPlaylistID),[\(songs.map { "\($0.kind.rawValue):\($0.id)" }.joined(separator: ","))])"
        )
    }

    /// Songs whose rating fails on its own, for an edit that goes song by song.
    var ratingFailsFor: Set<String> = []

    func setRating(_ rating: AppleMusicRating?, songID: String, isLibraryID: Bool) async throws {
        if let ratingError { throw ratingError }
        if ratingFailsFor.contains(songID) { throw URLError(.timedOut) }
        let value = rating.map { $0 == .love ? "love" : "dislike" } ?? "clear"
        calls.append("rate(\(value),\(songID),\(isLibraryID ? "library" : "catalog"))")
        if rating == .love { lovedIDs.insert(songID) } else { lovedIDs.remove(songID) }
    }

    /// The songs the account loved, by catalog or cloud library ID; a rating changes it.
    var lovedIDs: Set<String> = []
    /// The playlists the account can't edit, in the order the API lists them.
    var readOnlyIDs: [String] = []
    /// Reads behind Liked Songs and song statuses, kept apart from the edits in `calls`.
    var reads: [String] {
        get { lockedReads.withLock { $0 } }
        set { lockedReads.withLock { $0 = newValue } }
    }
    /// Tied playlists are read at the same time (#1293).
    private let lockedReads = OSAllocatedUnfairLock(initialState: [String]())
    var lovedSongIDsError: Error?

    private func record(_ read: String) {
        lockedReads.withLock { $0.append(read) }
    }

    func readOnlyPlaylistIDs() async throws -> [String] {
        record("readOnlyPlaylistIDs")
        return (favourites == nil ? [] : [Self.favouritesID]) + readOnlyIDs
    }

    /// A content source's songs served as Favourite Songs (`p.favourites`), every one loved: what
    /// a mock source's library songs were to Liked Songs before #1268.
    var favourites: (() async throws -> [Song])?
    static let favouritesID = "p.favourites"
    private var favouriteIDs: Set<String> = []

    func lovedSongIDs(libraryIDs: [String], catalogIDs: [String]) async throws -> Set<String> {
        record(
            "lovedSongIDs(library:\(libraryIDs.joined(separator: ",")) catalog:\(catalogIDs.joined(separator: ",")))")
        if let lovedSongIDsError { throw lovedSongIDsError }
        return Set(libraryIDs + catalogIDs).intersection(lovedIDs.union(favouriteIDs))
    }

    func editablePlaylists() async throws -> [AppleMusicCloudPlaylist] {
        calls.append("editablePlaylists")
        return playlists
    }

    var playlistTextsResult: Result<[AppleMusicCloudPlaylistText], Error> = .success([])

    /// Runs while the playlists' texts are loading, before they come back.
    var whilePlaylistTextsLoad: (() -> Void)?

    func playlistTexts() async throws -> [AppleMusicCloudPlaylistText] {
        calls.append("playlistTexts")
        whilePlaylistTextsLoad?()
        return try playlistTextsResult.get()
    }

    func playlistText(cloudPlaylistID: String) async throws -> AppleMusicCloudPlaylistText? {
        calls.append("playlistText(\(cloudPlaylistID))")
        return try playlistTextsResult.get().first { $0.id == cloudPlaylistID }
    }

    var playlistSongs: [Song] = []
    /// Songs by playlist; a playlist not in it has `playlistSongs`.
    var songsByPlaylist: [String: [Song]] = [:]
    /// Runs when a playlist's first page is read and handed over, before the rest is.
    var beforeRestOfPlaylist: (() async -> Void)?
    func playlistTracks(
        cloudPlaylistID: String, maxPages: Int, afterFirstPage: ([Song]) async throws -> Void
    ) async throws -> [Song] {
        let isWhole = maxPages >= MusicDataRequestCloudLibrary.maxPlaylistTrackPages
        record(
            isWhole ? "playlistTracks(\(cloudPlaylistID))" : "playlistTracks(\(cloudPlaylistID), pages:\(maxPages))")
        let songs: [Song]
        if cloudPlaylistID == Self.favouritesID, let favourites {
            songs = try await favourites()
            favouriteIDs = Set(songs.map(\.id.rawValue))
        } else {
            songs = songsByPlaylist[cloudPlaylistID] ?? playlistSongs
        }
        let pageSize = AppleMusicCloudRequests.playlistTracksPageSize
        if maxPages > 1, songs.count > pageSize {
            let start = Array(songs.prefix(pageSize))
            try await afterFirstPage(start)
            await beforeRestOfPlaylist?()
        }
        return Array(songs.prefix(maxPages * pageSize))
    }
}

final class MockMusicApp: MusicAppLibraryControlling, @unchecked Sendable {
    var calls: [String] = []
    var isRunning = true
    /// The matches of each `removeFromLibrary`, for checks on more than their description.
    var matches: [[MusicAppTrackMatch]] = []
    var error: Error?
    /// Every time Music was asked to remove songs from the library, also when it failed (#1284).
    var removeFromLibraryTries = 0
    /// Runs once at the start of the next `removeFromLibrary`, for what happens meanwhile.
    var whileRemoving: (([MusicAppTrackMatch]) async throws -> Void)?

    func removeFromLibrary(_ tracks: [MusicAppTrackMatch]) async throws {
        removeFromLibraryTries += 1
        if let step = whileRemoving {
            whileRemoving = nil
            try await step(tracks)
        }
        if let error { throw error }
        matches.append(tracks)
        calls.append("removeFromLibrary([\(tracks.map(Self.describe).joined(separator: ", "))])")
    }

    func removeFromPlaylist(_ playlist: MusicAppPlaylistMatch, removals: [MusicAppPlaylistRemoval]) async throws {
        if let error { throw error }
        let list = removals.map { "\(Self.describe($0.track))@\($0.positions)" }.joined(separator: ",")
        calls.append("removeFromPlaylist(\(Self.describe(playlist)),[\(list)])")
    }

    func renamePlaylist(_ playlist: MusicAppPlaylistMatch, to name: String) async throws {
        if let error { throw error }
        calls.append("rename(\(Self.describe(playlist)),\(name))")
    }

    func deletePlaylist(_ playlist: MusicAppPlaylistMatch) async throws {
        if let error { throw error }
        calls.append("delete(\(Self.describe(playlist)))")
    }

    func addToPlaylist(_ playlist: MusicAppPlaylistMatch, tracks: [MusicAppTrackMatch]) async throws {
        if let error { throw error }
        calls.append("addToPlaylist(\(Self.describe(playlist)),[\(tracks.map(Self.describe).joined(separator: ", "))])")
    }

    func reorderPlaylist(_ playlist: MusicAppPlaylistMatch, expectedPersistentIDs: [String], moveToEnd: [Int])
        async throws
    {
        if let error { throw error }
        calls.append(
            "reorder(\(Self.describe(playlist)),[\(expectedPersistentIDs.joined(separator: ","))],\(moveToEnd))")
    }

    var createdPersistentID = "00000000000000FF"

    func createPlaylist(name: String, tracks: [MusicAppTrackMatch]) async throws -> String {
        if let error { throw error }
        calls.append("createPlaylist(\(name),[\(tracks.map(Self.describe).joined(separator: ", "))])")
        return createdPersistentID
    }

    private static func describe(_ value: Any) -> String {
        String(describing: value)
            .replacingOccurrences(of: "Spotiglass.MusicAppTrackMatch.", with: "")
            .replacingOccurrences(of: "Spotiglass.MusicAppPlaylistMatch.", with: "")
    }
}

private final class RecordingScriptRunner: MusicAppScriptRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []
    var scripts: [String] { lock.withLock { recorded } }
    var result: String?
    func run(_ source: String) async throws -> String? {
        lock.withLock { recorded.append(source) }
        return result
    }

    func settle(_ source: String) async throws -> String? {
        lock.withLock { recorded.append(source) }
        return nil
    }
}

// MARK: - Provider wiring and reads

final class AppleMusicProviderEditWiringTests: XCTestCase {
    private var lookup: MockLibraryLookup!
    private var cloud: MockCloudLibrary!
    private var musicApp: MockMusicApp!
    private var pending: AppleMusicPendingLibraryEdits!
    private var source: EditTestContentSource!
    private var provider: AppleMusicBrowsingProvider!

    override func setUp() {
        super.setUp()
        makeEditor()
    }

    private func makeEditor() {
        lookup = MockLibraryLookup()
        cloud = MockCloudLibrary()
        musicApp = MockMusicApp()
        pending = AppleMusicPendingLibraryEdits()
        source = EditTestContentSource()
        provider = AppleMusicBrowsingProvider(
            source: source,
            editor: AppleMusicLibraryEditor(
                lookup: lookup, cloud: cloud, musicApp: musicApp, pending: pending,
                songReferences: AppleMusicSongReferenceRegistry()
            )
        )
    }

    func testEveryProviderEditReachesItsRoute() async throws {
        lookup.songsByID["i.1"] = AppleMusicLibraryEditorTests.librarySong(
            "i.1", catalog: "11", persistent: "000000000000000A")
        lookup.albumsByID["-5"] = AppleMusicAlbumReference(
            itemID: "-5", catalogID: "50", isInLibrary: true,
            librarySongs: [
                AppleMusicLibraryEditorTests.librarySong("i.2", catalog: "12", persistent: "000000000000000B")
            ])
        cloud.createdPlaylistID = "p.new"

        try await provider.saveTracks(ids: ["699902614"])
        try await provider.removeSavedTracks(ids: ["i.1"])
        let songStatuses = try await provider.savedTrackStatuses(ids: ["i.1", "699902614"])
        try await provider.saveAlbums(ids: ["1440"])
        try await provider.removeSavedAlbums(ids: ["-5"])
        let albumStatuses = try await provider.savedAlbumStatuses(ids: ["1440", "-5"])
        let created = try await provider.createPlaylist(userID: "ignored", name: "Spotiglass test", isPublic: true)
        try await provider.addTracksToPlaylist(playlistID: "p.new", uris: ["applemusic:song:i.1"])
        try await provider.removeTracksFromPlaylist(
            playlistID: "-1",
            items: [MusicPlaylistTrackRemoval(uri: "applemusic:song:i.1", positions: [0])],
            snapshotID: nil
        )
        try await provider.updatePlaylist(playlistID: "-1", name: "New")
        try await provider.deletePlaylist(playlistID: "-1")

        XCTAssertEqual(songStatuses, [false, true], "the unlike and the like show at once")
        XCTAssertEqual(albumStatuses, [true, false])
        XCTAssertEqual(created.id, "p.new")
        XCTAssertEqual(created.ownerName, SpotiglassL10n.string("appleMusic.library.owner"))
        XCTAssertEqual(
            cloud.calls.filter { !$0.hasPrefix("rate") },
            [
                "addToLibrary(songs:699902614 albums:)",
                "addToLibrary(songs: albums:1440)",
                "createPlaylist(Spotiglass test)",
                "addToPlaylist(p.new,[songs:11])",
            ])
        XCTAssertEqual(musicApp.calls.count, 4, "the unlike deletes nothing (#1268)")
    }

    func testReadsShowEditsTheLibraryHasNotCaughtUpWith() async throws {
        cloud.readOnlyIDs = ["p.favourites"]
        cloud.songsByPlaylist["p.favourites"] = [
            try AppleMusicFixtures.song(id: "i.kept", title: "Kept"),
            try AppleMusicFixtures.song(id: "i.gone", title: "Gone"),
        ]
        cloud.lovedIDs = ["i.kept", "i.gone"]
        source.tracksByPlaylistID["-1"] = [.song(try AppleMusicFixtures.song(id: "-30", title: "In playlist"))]
        pending.recordUnlovedSong(["i.gone"])
        pending.recordCreatedPlaylist(
            MusicPlaylistSummary(
                id: "p.new", name: "Spotiglass test", ownerID: "apple-music-library", ownerName: "You",
                imageURL: nil, trackCount: 0, snapshotID: "applemusic"
            ))
        pending.recordPlaylistAdditions(
            [
                (
                    AppleMusicLibraryEditorTests.track(id: "506650076", name: "Added"),
                    AppleMusicSongReference(itemID: "506650076", catalogID: "506650076", isInLibrary: true)
                )
            ],
            route: .api, playlistID: "-1",
            shown: [AppleMusicLibraryEditorTests.track(id: "-30", name: "In playlist")]
        )

        let liked = try await provider.currentUserSavedTracks(limit: 50, maxPages: nil)
        let playlists = try await provider.currentUserPlaylists(limit: 50)
        let tracks = try await provider.playlistTracks(playlistID: "-1", limit: 100, maxPages: 1)

        XCTAssertEqual(liked.tracks.compactMap(\.trackID), ["i.kept"])
        XCTAssertEqual(playlists.map(\.id), ["p.new"])
        XCTAssertEqual(tracks.compactMap(\.trackID), ["-30", "506650076"])
    }

    func testANewCloudPlaylistIsReadFromTheAPIUntilTheLibraryHasIt() async throws {
        cloud.playlistSongs = [try AppleMusicFixtures.song(id: "i.9", title: "Disparate Youth")]
        let tracks = try await provider.playlistTracks(playlistID: "p.new", limit: 100, maxPages: 1)
        XCTAssertEqual(tracks.compactMap(\.trackID), ["i.9"])

        do {
            _ = try await provider.playlistTracks(playlistID: "-404", limit: 100, maxPages: 1)
            XCTFail("expected not found")
        } catch {
            XCTAssertEqual(error as? AppleMusicBrowsingError, .notFound)
        }
    }
}

final class MusicDataRequestCloudLibraryTests: XCTestCase {
    func testEditsSendTheirRequests() async throws {
        let paths = PathRecorder()
        let library = MusicDataRequestCloudLibrary { request in
            paths.append("\(request.httpMethod ?? "") \(request.url?.path ?? "")")
            return Data()
        }

        try await library.addToLibrary(songCatalogIDs: ["1"], albumCatalogIDs: [])
        try await library.addToLibrary(songCatalogIDs: [], albumCatalogIDs: [])
        try await library.addToPlaylist(cloudPlaylistID: "p.1", songs: [AppleMusicCloudSong(id: "1", kind: .catalog)])
        try await library.addToPlaylist(cloudPlaylistID: "p.1", songs: [])
        try await library.setRating(.dislike, songID: "1", isLibraryID: false)

        XCTAssertEqual(
            paths.values,
            [
                "POST /v1/me/library",
                "POST /v1/me/library/playlists/p.1/tracks",
                "PUT /v1/me/ratings/songs/1",
            ])
    }

    func testPlaylistTracksDecodeLibrarySongs() async throws {
        let library = MusicDataRequestCloudLibrary { _ in
            Data(
                #"{"data":[{"id":"i.9","type":"library-songs","attributes":{"name":"Disparate Youth","artistName":"Santigold","playParams":{"id":"i.9","kind":"song","catalogId":"506650076","isLibrary":true}}}]}"#
                    .utf8)
        }
        let songs = try await library.playlistTracks(cloudPlaylistID: "p.1")
        XCTAssertEqual(songs.map(\.id.rawValue), ["i.9"])
        XCTAssertEqual(AppleMusicSongIdentity(encoding: songs[0]).catalogID, "506650076")
    }

    func testAnEmptyCreateResponseIsAFailure() async {
        let library = MusicDataRequestCloudLibrary { _ in Data(#"{"data":[]}"#.utf8) }
        await assertThrowsEditError(.requestFailed) { _ = try await library.createPlaylist(name: "x", songs: []) }
    }
}

extension MusicPlaylistTrackItem {
    fileprivate var trackID: String? {
        if case .track(let track) = content { return track.id }
        return nil
    }
}

final class EditTestContentSource: AppleMusicContentSource, @unchecked Sendable {
    var songs: [Song] = []
    /// Never the real Apple Music API: a provider made without an editor of its own uses this.
    let cloud = MockCloudLibrary()
    var cloudLibrary: any AppleMusicCloudLibrary { cloud }
    var tracksByPlaylistID: [String: [Track]] = [:]
    var playlists: [Playlist] = []

    /// Thrown by the playlists read while set.
    var playlistsError: Error?

    /// Holds the playlists read after it read its first page, with `onLibraryPlaylists` run then.
    var libraryPlaylistsGate: LibraryEditsGate?
    var onLibraryPlaylists: (@Sendable () -> Void)?

    func libraryPlaylists(limit: Int, offset: Int) async throws -> [Playlist] {
        if let playlistsError { throw playlistsError }
        let page = offset == 0 ? playlists : []
        let gate = libraryPlaylistsGate
        onLibraryPlaylists?()
        await gate?.wait()
        return page
    }
    /// Holds the batch read, with `onLibraryTracks` run once it started.
    var libraryTracksGate: LibraryEditsGate?
    var onLibraryTracks: (@Sendable () -> Void)?

    /// The same tracks as a playlist read: like the real library, they lag behind an edit.
    func libraryPlaylistTracks(playlistIDs: [String]) async throws -> [String: [Track]] {
        let read = tracksByPlaylistID.filter { playlistIDs.contains($0.key) && !$0.value.isEmpty }
        onLibraryTracks?()
        await libraryTracksGate?.wait()
        return read
    }
    /// Holds a playlist read after it read its rows, with `onPlaylistTracks` run then.
    var playlistTracksGate: LibraryEditsGate?
    var onPlaylistTracks: (@Sendable () -> Void)?

    func playlistTracks(playlistID: String, limit: Int) async throws -> [Track]? {
        let read = tracksByPlaylistID[playlistID]
        let gate = playlistTracksGate
        onPlaylistTracks?()
        await gate?.wait()
        return read
    }
    func libraryPlaylist(id: String) async throws -> Playlist? { playlists.first { $0.id.rawValue == id } }
    func catalogPlaylist(id: String) async throws -> Playlist? { nil }
    func librarySongs(limit: Int, offset: Int) async throws -> [Song] { offset == 0 ? songs : [] }
    func recentlyPlayedSongs(limit: Int) async throws -> [Song] { [] }
    func recommendedPlaylists() async throws -> [Playlist] { [] }
    func album(id: String) async throws -> Album? { nil }
    func artist(id: String) async throws -> Artist? { nil }
    func libraryAlbum(id: String) async throws -> Album? { nil }
    func libraryArtist(id: String) async throws -> Artist? { nil }
    func catalogSongs(ids: [String]) async throws -> [Song] { [] }
    func tracks(of album: Album, limit: Int) async throws -> [Track] { [] }
    func albums(of artist: Artist, limit: Int) async throws -> [Album] { [] }
    func artistTopSongs(artistID: String) async throws -> [Song] { [] }
    func catalogSearch(term: String, limit: Int, offset: Int) async throws -> AppleMusicSearchItems {
        AppleMusicSearchItems()
    }
    func librarySearch(term: String, limit: Int) async throws -> AppleMusicSearchItems { AppleMusicSearchItems() }
    func storefrontCountryCode() async throws -> String { "ch" }
    func catalogSongReleases(catalogIDs: [String]) async throws -> [String: AppleMusicCatalogRelease] { [:] }
    func catalogAlbumRatings(catalogIDs: [String]) async throws -> [String: Bool] { [:] }
}

// MARK: - #395: playlist edits that failed or were left half done

/// The cases found testing a real library (macOS 27): rows of library playlists and library
/// albums are listed only under the Music persistent ID, with no catalog or cloud library ID.
final class AppleMusicPlaylistEditFixTests: XCTestCase {
    private var lookup: MockLibraryLookup!
    private var cloud: MockCloudLibrary!
    private var musicApp: MockMusicApp!
    private var pending: AppleMusicPendingLibraryEdits!
    private var editor: AppleMusicLibraryEditor!

    /// "Don't Stop The Music" in 18P1: the row's ID is the persistent ID, and that is all
    /// MusicKit gives for it.
    private let rowID = "-3017376107758730008"
    private let rowPersistentID = "D620206AAF4A44E8"

    override func setUp() {
        super.setUp()
        lookup = MockLibraryLookup()
        cloud = MockCloudLibrary()
        musicApp = MockMusicApp()
        pending = AppleMusicPendingLibraryEdits()
        editor = AppleMusicLibraryEditor(
            lookup: lookup, cloud: cloud, musicApp: musicApp, pending: pending,
            songReferences: AppleMusicSongReferenceRegistry()
        )
        lookup.songsByID[rowID] = AppleMusicSongReference(
            itemID: rowID, musicAppPersistentID: rowPersistentID, isInLibrary: true,
            title: "Don't Stop The Music", artistName: "Rihanna"
        )
        lookup.playlistsByID["-107247429512612591"] = AppleMusicPlaylistReference(
            name: "Spotiglass test", musicAppPersistentID: "FE82FB07F4D3B511"
        )
    }

    // Item 1

    func testAddingALibraryPlaylistRowToAPlaylistGoesThroughMusic() async throws {
        try await editor.addToPlaylist(playlistID: "-107247429512612591", songIDs: [rowID])

        XCTAssertEqual(
            musicApp.calls,
            [
                "addToPlaylist(persistentID(\"FE82FB07F4D3B511\"),[persistentID(\"\(rowPersistentID)\")])"
            ])
        XCTAssertEqual(cloud.calls, [], "the API has no ID for this song")
    }

    /// The real case: 18P1's songs are Apple Music songs listed in the playlist but not in the
    /// library (Music: 0 library tracks with that persistent ID), so Music has to find them in
    /// the playlist they were listed in.
    func testAPlaylistRowNotInTheLibraryIsFoundInItsPlaylist() async throws {
        let registry = AppleMusicSongReferenceRegistry()
        registry.remember(
            [
                .song(
                    try AppleMusicFixtures.song(
                        id: "-1192152853020385209", title: "Don't Stop The Music", artist: "Rihanna"))
            ],
            playlistID: "-1157253837592488300"
        )
        var reference = try XCTUnwrap(registry.reference(for: "-1192152853020385209"))
        // The real row encodes no catalog or cloud library ID (the fixture does).
        reference.catalogID = nil
        reference.cloudLibraryID = nil
        XCTAssertEqual(reference.musicAppPersistentID, "EF749F4BE5C06047")
        XCTAssertEqual(reference.sourcePlaylistPersistentID, "EFF09BC41F579694")
        lookup.songsByID["-1192152853020385209"] = reference

        try await editor.addToPlaylist(playlistID: "-107247429512612591", songIDs: ["-1192152853020385209"])

        XCTAssertEqual(
            musicApp.calls,
            [
                "addToPlaylist(persistentID(\"FE82FB07F4D3B511\"),[playlistEntry(persistentID: \"EF749F4BE5C06047\", playlistPersistentID: \"EFF09BC41F579694\")])"
            ])
    }

    func testMusicLooksForAPlaylistEntryInTheLibraryFirstThenInItsPlaylist() throws {
        let script = MusicAppScripts.addToPlaylist(
            .persistentID("FE82FB07F4D3B511"),
            tracks: [.playlistEntry(persistentID: "EF749F4BE5C06047", playlistPersistentID: "EFF09BC41F579694")]
        )

        let library = try XCTUnwrap(
            script.range(of: "set found to (every track of lib whose persistent ID is \"EF749F4BE5C06047\")"))
        let source = try XCTUnwrap(script.range(of: "every user playlist whose persistent ID is \"EFF09BC41F579694\""))
        let notFound = try XCTUnwrap(script.range(of: "if (count of found) is 0 then error"))
        XCTAssertLessThan(library.lowerBound, source.lowerBound)
        XCTAssertLessThan(source.lowerBound, notFound.lowerBound)
        // The only delete takes back songs this add appended to the target playlist, by position.
        let deletes = script.components(separatedBy: "\n").filter { $0.contains("delete") }
        XCTAssertEqual(deletes, ["delete track i of pl"])
    }

    func testCatalogSongsStillGoThroughTheAPI() async throws {
        cloud.playlists = [AppleMusicCloudPlaylist(id: "p.3VKWkReubWBYJJ7", name: "Spotiglass test")]

        try await editor.addToPlaylist(playlistID: "-107247429512612591", songIDs: ["699902614"])

        XCTAssertEqual(cloud.calls, ["editablePlaylists", "addToPlaylist(p.3VKWkReubWBYJJ7,[songs:699902614])"])
        XCTAssertEqual(musicApp.calls, [])
    }

    func testASongNeitherRouteCanAddIsRefusedBeforeAnythingIsSent() async {
        await assertThrowsEditError(.notEditable) {
            try await self.editor.addToPlaylist(playlistID: "-107247429512612591", songIDs: ["i.unknown"])
        }
        XCTAssertEqual(cloud.calls, [])
        XCTAssertEqual(musicApp.calls, [])
    }

    // Item 2

    func testNewPlaylistFromALibraryRowIsCreatedWithTheSongInOneMusicStep() async throws {
        musicApp.createdPersistentID = "FE82FB07F4D3B511"

        let summary = try await editor.createPlaylist(name: "Spotiglass test", ownerName: "You", songIDs: [rowID])

        XCTAssertEqual(musicApp.calls, ["createPlaylist(Spotiglass test,[persistentID(\"\(rowPersistentID)\")])"])
        XCTAssertEqual(cloud.calls, [], "no empty playlist through the API first")
        XCTAssertEqual(summary.id, "-107247429512612591", "the new playlist's persistent ID, the way MusicKit shows it")
        XCTAssertEqual(summary.trackCount, 1)
        XCTAssertEqual(pending.applied(toPlaylists: []).map(\.id), ["-107247429512612591"])
    }

    func testNewPlaylistWithCatalogSongsIsOneAPIRequest() async throws {
        cloud.createdPlaylistID = "p.new"
        lookup.catalogTracksByID["506650076"] = AppleMusicLibraryEditorTests.track(id: "506650076", name: "S&M")

        let summary = try await editor.createPlaylist(name: "Spotiglass test", ownerName: "You", songIDs: ["506650076"])

        XCTAssertEqual(cloud.calls, ["createPlaylist(Spotiglass test,[songs:506650076])"])
        XCTAssertEqual(summary.id, "p.new")
        XCTAssertEqual(summary.trackCount, 1)
        XCTAssertTrue(pending.hasPendingTracks(playlistID: "p.new"), "the song shows in the new playlist at once")
    }

    func testANewPlaylistWhoseSongCantBeAddedIsNeverCreated() async {
        await assertThrowsEditError(.notEditable) {
            _ = try await self.editor.createPlaylist(name: "Spotiglass test", ownerName: "You", songIDs: ["i.unknown"])
        }
        XCTAssertEqual(cloud.calls, [])
        XCTAssertEqual(musicApp.calls, [])
        XCTAssertEqual(pending.applied(toPlaylists: []), [])
    }

    func testAFailedCreateThroughTheAPILeavesNothingBehind() async {
        cloud.createError = AppleMusicLibraryEditError.requestFailed

        await assertThrowsEditError(.requestFailed) {
            _ = try await self.editor.createPlaylist(name: "Spotiglass test", ownerName: "You", songIDs: ["506650076"])
        }
        XCTAssertEqual(pending.applied(toPlaylists: []), [])
    }

    func testMusicCreatesThePlaylistOnlyAfterFindingEverySongAndDeletesItOnFailure() throws {
        let script = MusicAppScripts.createPlaylist(
            name: "Spotiglass \"test\"", tracks: [.persistentID(rowPersistentID)])

        let lookupLine = try XCTUnwrap(script.range(of: "whose persistent ID is \"\(rowPersistentID)\""))
        let makeLine = try XCTUnwrap(
            script.range(of: "make new user playlist with properties {name:\"Spotiglass \\\"test\\\"\"}"))
        XCTAssertLessThan(
            lookupLine.lowerBound, makeLine.lowerBound, "a song Music can't find stops it before the playlist exists")
        let rollback = try XCTUnwrap(
            script.range(
                of: "end if\ntry\nif newID is not \"\" then delete pl\non error cleanupMessage number cleanupNumber"))
        XCTAssertLessThan(makeLine.lowerBound, rollback.lowerBound)
        XCTAssertTrue(script.contains("set newID to (persistent ID of pl)"))
        XCTAssertTrue(script.hasSuffix("return newID\nend tell"))
    }

    func testMusicAddFindsThePlaylistAndEverySongBeforeAddingAny() throws {
        let script = MusicAppScripts.addToPlaylist(
            .persistentID("FE82FB07F4D3B511"), tracks: [.persistentID(rowPersistentID)])

        let playlist = try XCTUnwrap(
            script.range(of: "every user playlist whose persistent ID is \"FE82FB07F4D3B511\""))
        let song = try XCTUnwrap(script.range(of: "every track of lib whose persistent ID is \"\(rowPersistentID)\""))
        let duplicate = try XCTUnwrap(script.range(of: "duplicate (contents of songItem) to pl"))
        XCTAssertLessThan(playlist.lowerBound, duplicate.lowerBound)
        XCTAssertLessThan(song.lowerBound, duplicate.lowerBound)
    }

    /// Every script compiles against Music's own dictionary. A variable named like one of its
    /// classes ("source", "track") stops the script before it runs (-2741, seen in a real run).
    func testEveryMusicScriptCompiles() throws {
        let track = MusicAppTrackMatch.persistentID(rowPersistentID)
        let saved = MusicAppTrackMatch.metadata(name: "S&M", artist: "Rihanna", album: "Loud", addedSince: Date())
        let playlist = MusicAppPlaylistMatch.persistentID("FE82FB07F4D3B511")
        let entry = MusicAppTrackMatch.playlistEntry(
            persistentID: rowPersistentID, playlistPersistentID: "EFF09BC41F579694")
        let scripts =
            [
                MusicAppScripts.addToPlaylist(playlist, tracks: [track, saved, entry]),
                MusicAppScripts.createPlaylist(name: "Spotiglass test", tracks: [track, saved]),
                MusicAppScripts.removeFromLibrary([track, saved]),
                MusicAppScripts.removeFromPlaylist(
                    playlist, removals: [MusicAppPlaylistRemoval(track: saved, positions: [0, 2])]),
                MusicAppScripts.renamePlaylist(.name("Spotiglass test"), to: "Renamed"),
                MusicAppScripts.deletePlaylist(playlist),
            ]
            + [
                // What an edit runs after one of its changes answered late (#411), as the runner sends it.
                MusicAppScripts.finishRemovingFromLibrary([track, saved]),
                MusicAppScripts.finishRemovingFromPlaylist(playlist, entryIDs: ["4021", "4022"]),
                MusicAppScripts.finishRenaming(.name("Spotiglass test"), to: "Renamed"),
                MusicAppScripts.finishRenaming(playlist, to: "Renamed"),
                MusicAppScripts.finishDeleting(playlist),
                MusicAppScripts.takeBackAdd(playlist, progress: "5|\(rowPersistentID),EF749F4BE5C06047|"),
                MusicAppScripts.takeBackCreate(name: "Spotiglass test", progress: "FE82FB07F4D3B512|"),
                MusicAppScripts.takeBackCreate(name: "Spotiglass test", progress: "|FE82FB07F4D3B512"),
            ].map { MusicAppScripts.settling($0, seconds: 600) }
        for source in scripts {
            let timed = MusicAppScripts.withTimeout(source, seconds: 60)
            let script = try XCTUnwrap(NSAppleScript(source: timed))
            var error: NSDictionary?
            XCTAssertTrue(script.compileAndReturnError(&error), "\(error ?? [:])\n\(timed)")
        }
    }

    func testMusicPlaylistIDsMustComeBackAsHex() async {
        let runner = StubScriptRunner(result: "not an id")
        await assertThrowsEditError(.requestFailed) {
            _ = try await MusicAppLibraryScripting(runner: runner).createPlaylist(
                name: "x", tracks: [.persistentID(self.rowPersistentID)])
        }
        let created = try? await MusicAppLibraryScripting(runner: StubScriptRunner(result: "FE82FB07F4D3B511\n"))
            .createPlaylist(name: "x", tracks: [.persistentID(rowPersistentID)])
        XCTAssertEqual(created, "FE82FB07F4D3B511")
    }

    func testTheCreateRequestCarriesItsSongs() throws {
        let create = AppleMusicCloudRequests.createPlaylist(
            name: "Spotiglass test",
            songs: [
                AppleMusicCloudSong(id: "506650076", kind: .catalog),
                AppleMusicCloudSong(id: "i.9", kind: .library),
            ])
        XCTAssertEqual(
            String(decoding: try XCTUnwrap(create.httpBody), as: UTF8.self),
            #"{"attributes":{"description":"","name":"Spotiglass test"},"relationships":{"tracks":{"data":[{"id":"506650076","type":"songs"},{"id":"i.9","type":"library-songs"}]}}}"#
        )
    }

    // Item 3

    func testANewPlaylistsCountFollowsItsEdits() async throws {
        cloud.createdPlaylistID = "p.new"
        _ = try await editor.createPlaylist(name: "Spotiglass test", ownerName: "You", songIDs: ["506650076"])
        lookup.songsByID["506650076"] = AppleMusicSongReference(
            itemID: "506650076", catalogID: "506650076", musicAppPersistentID: "0000000000000001", isInLibrary: true
        )

        try await editor.removeFromPlaylist(
            playlistID: "p.new", removals: [(songID: "506650076", positions: [0])],
            shownTracks: [AppleMusicLibraryEditorTests.track(id: "506650076", name: "Song")])

        XCTAssertEqual(pending.applied(toPlaylists: []).first?.trackCount, 0, "not the 1 it was created with")
    }

    func testOnlyCatalogPlaylistIDsAreAskedOfTheCatalog() {
        XCTAssertTrue(MusicKitContentSource.isLibraryPlaylistID("p.3VKWkReubWBYJJ7"))
        XCTAssertTrue(MusicKitContentSource.isLibraryPlaylistID("-107247429512612591"))
        XCTAssertFalse(MusicKitContentSource.isLibraryPlaylistID("pl.u-8aAVZAeIqoJKV"))
        XCTAssertFalse(MusicKitContentSource.isLibraryPlaylistID("pl.f4d106fed2bd41149aaacabb233eb5eb"))
    }

    /// The library lookup found the song itself (not through a remembered row): the page still
    /// opens instead of failing, and shows the song the sidebar counts.
    func testAPlaylistMusicCreatedMomentsAgoOpensWithItsSongInsteadOfFailing() async throws {
        let song = try AppleMusicFixtures.song(id: rowID, title: "Don't Stop The Music", artist: "Rihanna")
        // A library song: MusicKit gives it the date it was added.
        var found = MusicKitLibraryLookup.reference(
            song, identity: AppleMusicSongIdentity(encoding: song), itemID: rowID, isInLibrary: true
        )
        found.catalogID = nil
        found.cloudLibraryID = nil
        lookup.songsByID[rowID] = found
        musicApp.createdPersistentID = "FE82FB07F4D3B511"
        let created = try await editor.createPlaylist(name: "Spotiglass test", ownerName: "You", songIDs: [rowID])
        let provider = AppleMusicBrowsingProvider(source: EditTestContentSource(), editor: editor)

        let items = try await provider.playlistTracks(playlistID: created.id, limit: 100, maxPages: 1)

        XCTAssertEqual(Self.names(items), ["Don't Stop The Music"])
    }

    private static func names(_ items: [MusicPlaylistTrackItem]) -> [String] {
        items.compactMap { item in
            guard case .track(let track) = item.content else { return nil }
            return track.name
        }
    }

    /// The 18P1 row the way the provider remembers it when it reads that playlist: no catalog or
    /// cloud library ID, only the persistent ID and the row itself.
    private func remembered18P1Row() throws -> AppleMusicSongReference {
        let registry = AppleMusicSongReferenceRegistry()
        registry.remember(
            [
                .song(
                    try AppleMusicFixtures.song(
                        id: "-1192152853020385209", title: "Don't Stop The Music", artist: "Rihanna"))
            ],
            playlistID: "-1157253837592488300"
        )
        var reference = try XCTUnwrap(registry.reference(for: "-1192152853020385209"))
        reference.catalogID = nil
        reference.cloudLibraryID = nil
        lookup.songsByID[reference.itemID] = reference
        return reference
    }

    func testANewPlaylistFromALibraryRowShowsItsSongBeforeTheLibraryListsIt() async throws {
        let row = try remembered18P1Row()
        musicApp.createdPersistentID = "FE82FB07F4D3B512"
        let created = try await editor.createPlaylist(name: "Spotiglass test", ownerName: "You", songIDs: [row.itemID])
        let provider = AppleMusicBrowsingProvider(source: EditTestContentSource(), editor: editor)

        let items = try await provider.playlistTracks(playlistID: created.id, limit: 100, maxPages: 1)

        XCTAssertEqual(Self.names(items), ["Don't Stop The Music"], "the sidebar says 1 track, so the page shows it")
    }

    /// #407 after #395: the library can take hours to show an add made from Spotiglass, so
    /// neither a refresh nor the count lookup may bring back the count from before the add.
    func testAPlaylistEditedFromSpotiglassIsCountedWithTheEdit() async throws {
        let row = try remembered18P1Row()
        let playlistID = "-107247429512612591"
        let source = EditTestContentSource()
        source.playlists = [try AppleMusicFixtures.playlist(id: playlistID, name: "Spotiglass test")]
        source.tracksByPlaylistID[playlistID] = [
            .song(try AppleMusicFixtures.song(id: "i.1", title: "One", artist: "Someone"))
        ]
        let provider = AppleMusicBrowsingProvider(source: source, editor: editor)
        _ = try await provider.currentUserPlaylists(limit: 50)
        let before = await provider.playlistTrackCounts(playlistIDs: [playlistID])
        XCTAssertEqual(before, [playlistID: 1])

        try await provider.addTracksToPlaylist(playlistID: playlistID, uris: ["applemusic:song:\(row.itemID)"])

        let listed = try await provider.currentUserPlaylists(limit: 50)
        XCTAssertNil(listed.first?.trackCount, "the count from before the add stays out of the listing")
        let after = await provider.playlistTrackCounts(playlistIDs: [playlistID])
        XCTAssertEqual(after, [playlistID: 2], "counted like the open playlist, with the added song")
    }

    /// A song removed from the library leaves every playlist (Music takes it out); while the
    /// library still lists it there, the count leaves it out like the open playlist does.
    func testASongRemovedFromTheLibraryIsNotCountedInItsPlaylists() async throws {
        let playlistID = "-107247429512612591"
        let source = EditTestContentSource()
        source.playlists = [try AppleMusicFixtures.playlist(id: playlistID, name: "Spotiglass test")]
        source.tracksByPlaylistID[playlistID] = [
            .song(try AppleMusicFixtures.song(id: rowID, title: "Don't Stop The Music", artist: "Rihanna")),
            .song(try AppleMusicFixtures.song(id: "i.1", title: "One", artist: "Someone")),
        ]
        let provider = AppleMusicBrowsingProvider(source: source, editor: editor)
        _ = try await provider.currentUserPlaylists(limit: 50)
        let before = await provider.playlistTrackCounts(playlistIDs: [playlistID])
        XCTAssertEqual(before, [playlistID: 2])

        try await provider.removeSavedAlbums(ids: [lookup.albumHolding([rowID])])

        let listed = try await provider.currentUserPlaylists(limit: 50)
        XCTAssertNil(listed.first?.trackCount, "the count with the removed song stays out of the listing")
        let after = await provider.playlistTrackCounts(playlistIDs: [playlistID])
        let shown = try await provider.playlistTracks(playlistID: playlistID, limit: 100, maxPages: 1)
        XCTAssertEqual(after, [playlistID: 1])
        XCTAssertEqual(after[playlistID], shown.count, "the sidebar and the open playlist agree")
    }

    /// Once the library shows a removal from Spotiglass, the count kept from before it must
    /// not come back: the playlist's version doesn't always change.
    func testACountFromBeforeALibraryRemovalDoesNotComeBack() async throws {
        let playlistID = "-107247429512612591"
        let source = EditTestContentSource()
        source.playlists = [try AppleMusicFixtures.playlist(id: playlistID, name: "Spotiglass test")]
        let removed = Track.song(
            try AppleMusicFixtures.song(id: rowID, title: "Don't Stop The Music", artist: "Rihanna"))
        let kept = Track.song(try AppleMusicFixtures.song(id: "i.1", title: "One", artist: "Someone"))
        source.tracksByPlaylistID[playlistID] = [removed, kept]
        let provider = AppleMusicBrowsingProvider(source: source, editor: editor)
        _ = try await provider.currentUserPlaylists(limit: 50)
        _ = await provider.playlistTrackCounts(playlistIDs: [playlistID])

        try await provider.removeSavedAlbums(ids: [lookup.albumHolding([rowID])])
        let whileListed = await provider.playlistTrackCounts(playlistIDs: [playlistID])
        XCTAssertEqual(whileListed, [playlistID: 1])
        // The library catches up: the playlist no longer lists the song.
        source.tracksByPlaylistID[playlistID] = [kept]

        let listed = try await provider.currentUserPlaylists(limit: 50)
        XCTAssertNotEqual(listed.first?.trackCount, 2, "the count from before the removal is gone")
        let counted = await provider.playlistTrackCounts(playlistIDs: [playlistID])
        XCTAssertEqual(counted, [playlistID: 1])
    }

    /// A playlist left out of the batch read because it had an edit, whose edit the library
    /// shows while that read runs, is still counted.
    func testAPlaylistWhoseEditClearsDuringTheBatchIsStillCounted() async throws {
        let row = try remembered18P1Row()
        let edited = "-107247429512612591"
        let other = "-2"
        let source = EditTestContentSource()
        source.playlists = [
            try AppleMusicFixtures.playlist(id: edited, name: "Spotiglass test"),
            try AppleMusicFixtures.playlist(id: other, name: "Other"),
        ]
        let one = Track.song(try AppleMusicFixtures.song(id: "i.1", title: "One", artist: "Someone"))
        source.tracksByPlaylistID[edited] = [one]
        source.tracksByPlaylistID[other] = [one]
        let provider = AppleMusicBrowsingProvider(source: source, editor: editor)
        _ = try await provider.currentUserPlaylists(limit: 50)
        try await provider.addTracksToPlaylist(playlistID: edited, uris: ["applemusic:song:\(row.itemID)"])
        XCTAssertTrue(pending.hasPendingTracks(playlistID: edited))

        let gate = LibraryEditsGate()
        let started = LibraryEditsGate()
        source.libraryTracksGate = gate
        source.onLibraryTracks = { started.open() }
        let counting = Task { await provider.playlistTrackCounts(playlistIDs: [edited, other]) }
        await started.wait()
        source.libraryTracksGate = nil
        // The library lists the added song now, and opening the playlist sees it.
        source.tracksByPlaylistID[edited] = [
            one, .song(try AppleMusicFixtures.song(id: row.itemID, title: "Don't Stop The Music", artist: "Rihanna")),
        ]
        _ = try await provider.playlistTracks(playlistID: edited, limit: 100, maxPages: 1)
        XCTAssertFalse(pending.hasPendingTracks(playlistID: edited))
        gate.open()
        let counts = await counting.value

        XCTAssertEqual(counts, [edited: 2, other: 1])
    }

    /// While a removal from the library is pending, counts are still kept (without the removed
    /// song), so a refresh doesn't read every playlist again for hours.
    func testCountsAreKeptWhileALibraryRemovalIsPending() async throws {
        let playlistID = "-107247429512612591"
        let source = EditTestContentSource()
        source.playlists = [try AppleMusicFixtures.playlist(id: playlistID, name: "Spotiglass test")]
        source.tracksByPlaylistID[playlistID] = [
            .song(try AppleMusicFixtures.song(id: rowID, title: "Don't Stop The Music", artist: "Rihanna")),
            .song(try AppleMusicFixtures.song(id: "i.1", title: "One", artist: "Someone")),
        ]
        let provider = AppleMusicBrowsingProvider(source: source, editor: editor)
        try await provider.removeSavedAlbums(ids: [lookup.albumHolding([rowID])])
        XCTAssertTrue(pending.hasRemovedSongs)
        _ = try await provider.currentUserPlaylists(limit: 50)
        let counted = await provider.playlistTrackCounts(playlistIDs: [playlistID])
        XCTAssertEqual(counted, [playlistID: 1])

        let listed = try await provider.currentUserPlaylists(limit: 50)
        XCTAssertEqual(listed.first?.trackCount, 1, "kept, without the removed song")
    }

    func testALibraryRowAddedToAPlaylistShowsThereBeforeTheLibraryListsIt() async throws {
        let row = try remembered18P1Row()
        let source = EditTestContentSource()
        source.tracksByPlaylistID["-107247429512612591"] = []
        let provider = AppleMusicBrowsingProvider(source: source, editor: editor)

        try await editor.addToPlaylist(playlistID: "-107247429512612591", songIDs: [row.itemID])
        let items = try await provider.playlistTracks(playlistID: "-107247429512612591", limit: 100, maxPages: 1)

        XCTAssertEqual(Self.names(items), ["Don't Stop The Music"])
    }

    func testACatalogSongGoesIntoAPlaylistMusicCreatedMomentsAgo() async throws {
        musicApp.createdPersistentID = "FE82FB07F4D3B512"
        let created = try await editor.createPlaylist(name: "Spotiglass test", ownerName: "You", songIDs: [rowID])
        cloud.playlists = [AppleMusicCloudPlaylist(id: "p.fromMusic", name: "Spotiglass test")]

        try await editor.addToPlaylist(playlistID: created.id, songIDs: ["699902614"])

        XCTAssertEqual(cloud.calls, ["editablePlaylists", "addToPlaylist(p.fromMusic,[songs:699902614])"])
    }

    func testACatalogSongWaitsWhileTheCloudDoesNotListAPlaylistMusicJustCreated() async throws {
        musicApp.createdPersistentID = "FE82FB07F4D3B512"
        let created = try await editor.createPlaylist(name: "Spotiglass test", ownerName: "You", songIDs: [rowID])

        await assertThrowsEditError(.notInMusicYet) {
            try await self.editor.addToPlaylist(playlistID: created.id, songIDs: ["699902614"])
        }
    }

    /// Created through Music, then renamed to the name an older playlist has: the cloud list
    /// shows only the older one, which must never get the song.
    func testACatalogSongIsNeverAddedToAnOlderPlaylistWithTheNewName() async throws {
        musicApp.createdPersistentID = "FE82FB07F4D3B512"
        let created = try await editor.createPlaylist(name: "Spotiglass test", ownerName: "You", songIDs: [rowID])
        cloud.playlists = [AppleMusicCloudPlaylist(id: "p.older", name: "Spotiglass mix")]
        try await editor.renamePlaylist(playlistID: created.id, name: "Spotiglass mix")

        await assertThrowsEditError(.notInMusicYet) {
            try await self.editor.addToPlaylist(playlistID: created.id, songIDs: ["699902614"])
        }
        XCTAssertFalse(cloud.calls.contains { $0.hasPrefix("addToPlaylist") })
    }

    func testAMusicAddThatFailsPartwayTakesBackWhatItAdded() throws {
        let script = MusicAppScripts.addToPlaylist(
            .persistentID("FE82FB07F4D3B511"),
            tracks: [.persistentID(rowPersistentID), .persistentID("EF749F4BE5C06047")]
        )

        let before = try XCTUnwrap(script.range(of: "set countBefore to (count of tracks of pl)"))
        let noted = try XCTUnwrap(script.range(of: "set end of addedIDs to songID"))
        let add = try XCTUnwrap(script.range(of: "duplicate (contents of songItem) to pl"))
        let rollback = try XCTUnwrap(
            script.range(of: "end if\ntry\nrepeat with i from (count of tracks of pl) to (countBefore + 1) by -1"))
        XCTAssertLessThan(before.lowerBound, add.lowerBound)
        // Noted only once its add went through: a failed add must not claim a copy another
        // device appended meanwhile.
        XCTAssertLessThan(add.lowerBound, noted.lowerBound)
        XCTAssertLessThan(noted.lowerBound, rollback.lowerBound)
        // A song another device appended meanwhile has another persistent ID and stays.
        let guarded = try XCTUnwrap(script.range(of: "if addedIDs contains entryID then\ndelete track i of pl"))
        XCTAssertLessThan(rollback.lowerBound, guarded.lowerBound)
        XCTAssertTrue(
            script.contains("error errorMessage number errorNumber\nend try"), "the failure still reaches the editor")
    }

    func testACatalogSongIsNeverAddedToANamesakeOfAPlaylistMusicJustCreated() async throws {
        musicApp.createdPersistentID = "FE82FB07F4D3B512"
        let created = try await editor.createPlaylist(
            name: "Spotiglass test", ownerName: "You", songIDs: [rowID], existingIDsWithSameName: ["p.older"]
        )
        cloud.playlists = [AppleMusicCloudPlaylist(id: "p.older", name: "Spotiglass test")]

        await assertThrowsEditError(.ambiguousPlaylist) {
            try await self.editor.addToPlaylist(playlistID: created.id, songIDs: ["699902614"])
        }
        XCTAssertFalse(cloud.calls.contains { $0.hasPrefix("addToPlaylist") })
    }

    /// Unliked moments ago, then put into a new playlist: like an add, that brings it back, so
    /// the pending removal must not hide it in the new playlist.
    func testANewPlaylistBringsBackASongRemovedMomentsAgo() async throws {
        cloud.createdPlaylistID = "p.new"
        lookup.catalogTracksByID["506650076"] = AppleMusicLibraryEditorTests.track(id: "506650076", name: "S&M")
        pending.recordRemovedSong(["506650076"])

        _ = try await editor.createPlaylist(name: "Spotiglass test", ownerName: "You", songIDs: ["506650076"])

        XCTAssertFalse(pending.isRemoved(["506650076"]))
    }

    /// A destination with more distinct songs than the registry holds: reading it before the
    /// add must not cost the 18P1 row its playlist, or Music looks for it in the library only.
    func testReadingALongDestinationKeepsTheRowBeingAdded() async throws {
        let registry = AppleMusicSongReferenceRegistry()
        let registryLookup = RegistryLookup(registry: registry, playlists: lookup.playlistsByID)
        let editor = AppleMusicLibraryEditor(
            lookup: registryLookup, cloud: cloud, musicApp: musicApp, pending: pending, songReferences: registry
        )
        registry.remember(
            [
                .song(
                    try AppleMusicFixtures.song(
                        id: "-1192152853020385209", title: "Don't Stop The Music", artist: "Rihanna"))
            ],
            playlistID: "-1157253837592488300"
        )
        // The real row encodes no catalog or cloud library ID (the fixture does).
        var row = try XCTUnwrap(registry.reference(for: "-1192152853020385209"))
        row.catalogID = nil
        row.cloudLibraryID = nil
        registry.remember(row)
        let source = EditTestContentSource()
        source.tracksByPlaylistID["-107247429512612591"] = try (1...AppleMusicSongReferenceRegistry.maxEntries).map {
            .song(try AppleMusicFixtures.song(id: "-\($0)", title: "Song \($0)", artist: "Someone"))
        }
        let provider = AppleMusicBrowsingProvider(source: source, editor: editor)

        try await provider.addTracksToPlaylist(
            playlistID: "-107247429512612591", uris: ["applemusic:song:-1192152853020385209"])

        XCTAssertEqual(
            musicApp.calls.last?.contains(
                "playlistEntry(persistentID: \"EF749F4BE5C06047\", playlistPersistentID: \"EFF09BC41F579694\")"), true)
    }

    /// The question before an add (#1137) reads the destination first. With more distinct songs
    /// than the registry holds, that read must not cost the row being added its playlist either,
    /// and the destination's first song, pushed out of the registry by the rest, still counts under
    /// its catalog ID.
    func testTheDuplicateCheckReadOfALongDestinationKeepsTheRowBeingAdded() async throws {
        let registry = AppleMusicSongReferenceRegistry()
        let registryLookup = RegistryLookup(registry: registry, playlists: lookup.playlistsByID)
        let editor = AppleMusicLibraryEditor(
            lookup: registryLookup, cloud: cloud, musicApp: musicApp, pending: pending, songReferences: registry
        )
        registry.remember(
            [
                .song(
                    try AppleMusicFixtures.song(
                        id: "-1192152853020385209", title: "Don't Stop The Music", artist: "Rihanna"))
            ],
            playlistID: "-1157253837592488300"
        )
        var row = try XCTUnwrap(registry.reference(for: "-1192152853020385209"))
        row.catalogID = nil
        row.cloudLibraryID = nil
        registry.remember(row)
        let source = EditTestContentSource()
        source.tracksByPlaylistID["-107247429512612591"] = try (1...AppleMusicSongReferenceRegistry.maxEntries).map {
            .song(
                try AppleMusicFixtures.song(
                    id: "-\($0)", title: "Song \($0)", artist: "Someone", catalogID: $0 == 1 ? "1001" : nil))
        }
        let provider = AppleMusicBrowsingProvider(source: source, editor: editor)
        let uris = ["applemusic:song:-1192152853020385209"]

        let read = try await provider.playlistRowsForAdd(
            playlistID: "-107247429512612591", limit: 50, maxPages: 200, adding: uris)
        XCTAssertEqual(read.rows.count, AppleMusicSongReferenceRegistry.maxEntries)
        XCTAssertNil(registry.reference(for: "-1"), "the first song is out of the registry")
        XCTAssertTrue(read.otherIDs.isSuperset(of: ["-1", "1001"]), "and still counts under its catalog ID")
        XCTAssertEqual(
            registry.reference(for: "-1192152853020385209")?.sourcePlaylistPersistentID, "EFF09BC41F579694",
            "the row being added is still known, with the playlist it came from")
        try await provider.addTracksToPlaylist(playlistID: "-107247429512612591", uris: uris)

        XCTAssertEqual(
            musicApp.calls.last?.contains(
                "playlistEntry(persistentID: \"EF749F4BE5C06047\", playlistPersistentID: \"EFF09BC41F579694\")"), true)
    }

    // Item 4

    /// A library song isn't liked for being in the library (#1268): before Favourite Songs was
    /// read, only a lookup can tell.
    func testALibrarySongNeedsALookupBeforeFavouriteSongsWasRead() {
        XCTAssertNil(editor.knownSongStatus(id: "i.aJGomv4H36dmrrA"))
        XCTAssertNil(editor.knownSongStatus(id: "699902614"), "a catalog song needs the lookup")
        XCTAssertNil(editor.knownSongStatus(id: rowID), "a forgotten playlist row needs the lookup")
        pending.recordUnlovedSong([rowID])
        XCTAssertEqual(editor.knownSongStatus(id: rowID), false, "unliked moments ago")
    }

    // Item 5

    @MainActor
    func testScriptsRunOffTheMainThreadWithATimeout() async throws {
        let seen = ScriptCapture()
        let runner = AppleEventMusicAppScriptRunner(
            prepare: {},
            execute: { source in
                seen.record(source: source, onMain: Thread.isMainThread)
                return "done"
            })

        let result = try await runner.run("tell application \"Music\" to get name")

        XCTAssertEqual(result, "done")
        XCTAssertEqual(seen.onMain, false, "Music's answer must never block the windows")
        XCTAssertEqual(seen.source, "with timeout of 60 seconds\ntell application \"Music\" to get name\nend timeout")
    }

    func testAMusicThatDoesNotAnswerReadsAsUnavailable() {
        XCTAssertEqual(MusicAppScripts.editError(forScriptErrorNumber: -1712), .musicUnavailable)
    }
}

/// The live lookup's order: a remembered row first, else a bare persistent-ID reference.
private final class RegistryLookup: AppleMusicLibraryLookup, @unchecked Sendable {
    let registry: AppleMusicSongReferenceRegistry
    let playlists: [String: AppleMusicPlaylistReference]

    init(registry: AppleMusicSongReferenceRegistry, playlists: [String: AppleMusicPlaylistReference]) {
        self.registry = registry
        self.playlists = playlists
    }

    func songs(ids: [String]) async throws -> [AppleMusicSongReference] {
        ids.map { id in
            registry.reference(for: id)
                ?? AppleMusicSongReference(
                    itemID: id,
                    musicAppPersistentID: AppleMusicLibraryEditor.musicAppPersistentID(fromMusicKitID: id),
                    isInLibrary: true
                )
        }
    }

    func catalogTracks(ids: [String]) async throws -> [MusicTrack] { [] }
    func catalogAlbumTracks(albumIDs: [String]) async throws -> [CatalogAlbumTracks] { [] }
    func albums(ids: [String]) async throws -> [AppleMusicAlbumReference] { [] }
    func playlist(id: String) async throws -> AppleMusicPlaylistReference? { playlists[id] }
    func libraryIdentity(of reference: AppleMusicSongReference) async throws -> AppleMusicSongIdentity? { nil }
}

private final class StubScriptRunner: MusicAppScriptRunning, @unchecked Sendable {
    let result: String?
    init(result: String?) { self.result = result }
    func run(_ source: String) async throws -> String? { result }
    func settle(_ source: String) async throws -> String? { nil }
}

private final class ScriptCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var values: (source: String?, onMain: Bool?) = (nil, nil)
    var source: String? { lock.withLock { values.source } }
    var onMain: Bool? { lock.withLock { values.onMain } }
    func record(source: String, onMain: Bool) { lock.withLock { values = (source, onMain) } }
}

// MARK: - A change Music answers after the timeout (#411)

/// Music runs a slow change to the end even after AppleScript stopped waiting for it. Each test
/// replays that: the edit script's change times out (`MusicAppLateChange`, as the real script
/// reports it), Music finishes it meanwhile, and the edit has to end in a state it reports truthfully.
final class AppleMusicLateMusicChangeTests: XCTestCase {
    private var lookup: MockLibraryLookup!
    private var cloud: MockCloudLibrary!
    private var runner: LateChangeRunner!
    private var pending: AppleMusicPendingLibraryEdits!
    private var editor: AppleMusicLibraryEditor!

    /// "Don't Stop The Music" and "S&M" from 18P1, and the throwaway playlist.
    private let rowID = "-1192152853020385209"
    private let rowPersistentID = "EF749F4BE5C06047"
    private let secondRowID = "3098427437907169779"
    private let secondPersistentID = "2AFFD356AEC7D1F3"
    private let playlistID = "-107247429512612591"

    override func setUp() {
        super.setUp()
        lookup = MockLibraryLookup()
        cloud = MockCloudLibrary()
        runner = LateChangeRunner()
        pending = AppleMusicPendingLibraryEdits()
        editor = AppleMusicLibraryEditor(
            lookup: lookup, cloud: cloud, musicApp: MusicAppLibraryScripting(runner: runner), pending: pending,
            songReferences: AppleMusicSongReferenceRegistry()
        )
        lookup.songsByID[rowID] = AppleMusicSongReference(
            itemID: rowID, musicAppPersistentID: rowPersistentID, isInLibrary: true,
            title: "Don't Stop The Music", artistName: "Rihanna"
        )
        lookup.songsByID[secondRowID] = AppleMusicSongReference(
            itemID: secondRowID, musicAppPersistentID: secondPersistentID, isInLibrary: true,
            title: "S&M", artistName: "Rihanna"
        )
        lookup.playlistsByID[playlistID] = AppleMusicPlaylistReference(
            name: "Spotiglass test", musicAppPersistentID: "FE82FB07F4D3B511"
        )
    }

    func testAnAlbumRemovalWhoseDeleteAnswersLateIsFinishedAndShown() async throws {
        runner.lateProgress = ""

        try await editor.removeAlbums(ids: [lookup.albumHolding([rowID, secondRowID])])

        let settle = try XCTUnwrap(runner.settled.first)
        XCTAssertTrue(settle.contains("persistent ID is \"\(rowPersistentID)\""))
        XCTAssertTrue(settle.contains("persistent ID is \"\(secondPersistentID)\""))
        // Gone already means the late delete took it; nothing errors on it.
        XCTAssertTrue(settle.contains("if (count of found) is 1 then delete (item 1 of found)"))
        XCTAssertFalse(settle.contains("number \(MusicAppScripts.notFoundError)"))
        XCTAssertTrue(pending.isRemoved([rowID]), "playlists show the removal")
    }

    func testAnAddThatAnswersLateIsTakenBackOnceMusicIsDone() async throws {
        // Music had 5 songs in the playlist, added the first song and was still adding the second.
        runner.lateProgress = "5|\(rowPersistentID)|\(secondPersistentID)"

        await assertThrowsEditError(.musicUnavailable) {
            try await self.editor.addToPlaylist(playlistID: self.playlistID, songIDs: [self.rowID, self.secondRowID])
        }

        let settle = try XCTUnwrap(runner.settled.first)
        XCTAssertTrue(settle.contains("persistent ID is \"FE82FB07F4D3B511\""))
        XCTAssertTrue(settle.contains("set countBefore to 5"))
        XCTAssertTrue(settle.contains("set addedIDs to {\"\(rowPersistentID)\", \"\(secondPersistentID)\"}"))
        XCTAssertTrue(settle.contains("if addedIDs contains entryID then\ndelete track i of pl"))
        XCTAssertFalse(pending.hasPendingTracks(playlistID: playlistID), "the playlist shows no add that didn't stay")
    }

    func testANewPlaylistThatAnswersLateIsDeletedAgain() async throws {
        lookup.songsByID[rowID]?.sourcePlaylistPersistentID = "EFF09BC41F579694"
        runner.lateProgress = "FE82FB07F4D3B512|"

        await assertThrowsEditError(.musicUnavailable) {
            _ = try await self.editor.createPlaylist(name: "Spotiglass test", ownerName: "You", songIDs: [self.rowID])
        }

        XCTAssertEqual(
            runner.settled,
            [
                "tell application \"Music\"\ndelete (every user playlist whose persistent ID is \"FE82FB07F4D3B512\")\nend tell"
            ])
    }

    func testAPlaylistMusicMadeLateIsFoundAmongTheNamesakes() {
        // The make itself answered late, so the script never learned the new playlist's ID.
        let settle = MusicAppScripts.takeBackCreate(name: "Spotiglass test", progress: "|AAAAAAAAAAAAAAAA")

        XCTAssertTrue(settle.contains("set namesakesBefore to {\"AAAAAAAAAAAAAAAA\"}"))
        XCTAssertTrue(
            settle.contains("repeat with candidate in (every user playlist whose name is \"Spotiglass test\")"))
        XCTAssertTrue(settle.contains("if (count of made) is 1 then delete (item 1 of made)"))
    }

    /// The namesake search, run for real on stand-in playlists: one new namesake is the one this
    /// edit made; two (one made on another device during the wait) can't be told apart.
    func testOnlyAPlaylistThatIsClearlyTheNewOneIsDeleted() throws {
        let settle = MusicAppScripts.takeBackCreate(name: "Spotiglass test", progress: "|AAAA")
        let start = try XCTUnwrap(settle.range(of: "set made to {}")?.lowerBound)
        let end = try XCTUnwrap(settle.range(of: "end tell", options: .backwards)?.lowerBound)
        let search = String(settle[start..<end])
            .replacingOccurrences(of: "(every user playlist whose name is \"Spotiglass test\")", with: "namesakes")
            .replacingOccurrences(of: "(persistent ID of candidate)", with: "(contents of candidate)")
            .replacingOccurrences(of: "delete (item 1 of made)", with: "return \"deleted \" & (item 1 of made)")
        func run(_ namesakes: [String]) throws -> String? {
            let list = namesakes.map { "\"\($0)\"" }.joined(separator: ", ")
            let source = "set namesakesBefore to {\"AAAA\"}\nset namesakes to {\(list)}\n\(search)\nreturn \"kept\""
            return try AppleEventMusicAppScriptRunner.executeAppleScript(source)
        }

        XCTAssertEqual(try run(["AAAA", "BBBB"]), "deleted BBBB")
        XCTAssertEqual(try run(["AAAA"]), "kept", "the make never happened")
        XCTAssertThrowsError(try run(["AAAA", "BBBB", "CCCC"])) { error in
            XCTAssertEqual(error as? AppleMusicLibraryEditError, .ambiguousPlaylist)
        }
    }

    func testAPlaylistRemovalThatAnswersLateDeletesTheEntriesItPicked() async throws {
        runner.lateProgress = "4021,4022"

        try await editor.removeFromPlaylist(
            playlistID: playlistID, removals: [(songID: rowID, positions: [0, 3])],
            shownTracks: [rowID, "-1", "-2", rowID].map { AppleMusicLibraryEditorTests.track(id: $0, name: "Song") }
        )

        XCTAssertEqual(
            runner.settled.first?.contains(
                "delete (every track of pl whose id is 4021)\ndelete (every track of pl whose id is 4022)"), true)
        XCTAssertTrue(pending.hasPendingTracks(playlistID: playlistID), "the page shows the removal")
    }

    func testARenameOrDeleteThatAnswersLateIsFinished() async throws {
        runner.lateProgress = ""
        try await editor.renamePlaylist(playlistID: playlistID, name: "Renamed")
        try await editor.deletePlaylist(playlistID: playlistID)

        XCTAssertEqual(runner.settled.count, 2)
        XCTAssertTrue(runner.settled[0].contains("set name of pl to \"Renamed\""))
        XCTAssertTrue(
            runner.settled[1].hasPrefix(
                "tell application \"Music\"\nif (count of (every user playlist whose persistent ID is \"FE82FB07F4D3B511\")) is 0 then return"
            ), "a playlist the late delete took is done")
    }

    func testARenameByNameIsDoneOnceTheNewNameIsThere() {
        let settle = MusicAppScripts.finishRenaming(.name("Spotiglass test"), to: "Renamed")

        XCTAssertTrue(
            settle.contains(
                "if (count of (every user playlist whose name is \"Spotiglass test\")) is 0 and (count of (every user playlist whose name is \"Renamed\")) is greater than 0 then return"
            ))
    }

    /// An unlike timed out, Music carried the delete out, then quit before the settle got an
    /// answer: the song may be gone, so "Music didn't respond, try again" would be untrue.
    func testASettleThatFailsAnyOtherWaySaysTheChangeMayStillHappen() async {
        runner.lateProgress = ""
        runner.settleError = AppleMusicLibraryEditError.musicUnavailable

        await assertThrowsEditError(.musicStillBusy) {
            try await self.editor.removeAlbums(ids: [self.lookup.albumHolding([self.rowID])])
        }
        runner.settleError = AppleMusicLibraryEditError.notInMusicYet
        await assertThrowsEditError(.musicStillBusy) {
            try await self.editor.removeAlbums(ids: [self.lookup.albumHolding([self.rowID])])
        }
        runner.settleError = AppleMusicLibraryEditError.ambiguousSong
        // Two songs that match alike is a state worth naming as it is.
        await assertThrowsEditError(.ambiguousSong) {
            try await self.editor.removeAlbums(ids: [self.lookup.albumHolding([self.rowID])])
        }
    }

    func testAMusicThatStaysBusySaysTheChangeMayStillHappen() async {
        runner.lateProgress = ""
        runner.settleError = AppleMusicLibraryEditError.musicStillBusy

        await assertThrowsEditError(.musicStillBusy) {
            try await self.editor.removeAlbums(ids: [self.lookup.albumHolding([self.rowID])])
        }
        XCTAssertFalse(pending.isRemoved([rowID]), "nothing is shown as done while it is unknown")
        XCTAssertEqual(AppleMusicLibraryEditError.musicStillBusy.errorDescription?.isEmpty, false)
    }

    // The AppleScript parts, run for real (no Music needed: `error … number -1712` is exactly
    // what a change that timed out raises).

    func testAChangeThatTimesOutReportsItsProgress() throws {
        let source =
            (["set targetIDs to {4021, 4022}"]
            + MusicAppScripts.changes(["error \"Music got a time out.\" number -1712"], progress: "(targetIDs as text)"))
            .joined(separator: "\n")

        XCTAssertThrowsError(try AppleEventMusicAppScriptRunner.executeAppleScript(source)) { error in
            XCTAssertEqual(error as? MusicAppLateChange, MusicAppLateChange(progress: "4021,4022"))
        }
    }

    func testAnAddThatTimesOutReportsWhatItAdded() throws {
        // The add script's change part up to its timeout branch (the rollback after it needs
        // Music's dictionary), with Music's add replaced by the timeout it answered with.
        let script = MusicAppScripts.addToPlaylist(
            .persistentID("FE82FB07F4D3B511"), tracks: [.persistentID(rowPersistentID)])
        let start = try XCTUnwrap(script.range(of: "set countBefore to (count of tracks of pl)"))
        let branch = try XCTUnwrap(
            script.range(
                of: "number \(MusicAppScripts.lateChangeError)\nend if", range: start.upperBound..<script.endIndex))
        var part =
            (String(script[start.lowerBound..<branch.upperBound]) + "\nerror errorMessage number errorNumber\nend try")
            .replacingOccurrences(of: "set countBefore to (count of tracks of pl)", with: "set countBefore to 5")
            .replacingOccurrences(
                of: "repeat with songItem in pickedSongs", with: "repeat with songItem in {\"A1\", \"B2\"}"
            )
            .replacingOccurrences(
                of: "set songID to (persistent ID of (contents of songItem))",
                with: "set songID to (contents of songItem)")
        part = part.replacingOccurrences(
            of: "duplicate (contents of songItem) to pl",
            with: "if songID is \"B2\" then error \"Music got a time out.\" number -1712"
        )

        XCTAssertThrowsError(try AppleEventMusicAppScriptRunner.executeAppleScript(part)) { error in
            XCTAssertEqual(error as? MusicAppLateChange, MusicAppLateChange(progress: "5|A1|B2"))
        }
    }

    /// Adding C failed, and taking back B then timed out: Music still deletes B, but the
    /// rollback stopped before A. The edit must take back what is left once Music answers.
    func testARollbackThatTimesOutHalfwayIsFinishedAfterwards() throws {
        let rollback = ["if \"B2\" is not \"\" then error \"Music got a time out.\" number -1712"]
        let part =
            (["set countBefore to 5", "set addedIDs to {\"A1\", \"B2\"}"]
            + MusicAppScripts.cleanup(rollback, progress: "(countBefore as text) & \"|\" & (addedIDs as text) & \"|\""))
            .joined(separator: "\n")

        XCTAssertThrowsError(try AppleEventMusicAppScriptRunner.executeAppleScript(part)) { error in
            XCTAssertEqual(error as? MusicAppLateChange, MusicAppLateChange(progress: "5|A1,B2|"))
        }
        let add = MusicAppScripts.addToPlaylist(
            .persistentID("FE82FB07F4D3B511"), tracks: [.persistentID(rowPersistentID)])
        XCTAssertTrue(add.contains("on error cleanupMessage number cleanupNumber"), "the add's rollback can end late")
        let create = MusicAppScripts.createPlaylist(name: "Spotiglass test", tracks: [.persistentID(rowPersistentID)])
        XCTAssertTrue(
            create.contains("try\nif newID is not \"\" then delete pl\non error cleanupMessage"),
            "so can the new playlist's delete")
    }

    func testALookupThatTimesOutChangedNothing() throws {
        XCTAssertThrowsError(
            try AppleEventMusicAppScriptRunner.executeAppleScript("error \"Music got a time out.\" number -1712")
        ) { error in
            XCTAssertEqual(error as? AppleMusicLibraryEditError, .musicUnavailable)
        }
    }

    func testWaitingForMusicThatNeverAnswersEndsAsStillBusy() throws {
        let source = MusicAppScripts.settling("error \"Music got a time out.\" number -1712", seconds: 600)

        XCTAssertTrue(source.hasPrefix("with timeout of 600 seconds\n"))
        XCTAssertThrowsError(try AppleEventMusicAppScriptRunner.executeAppleScript(source)) { error in
            XCTAssertEqual(error as? AppleMusicLibraryEditError, .musicStillBusy)
        }
    }

    func testTheRunnerWaitsLongerOnlyWhenSettling() async throws {
        let seen = PathRecorder()
        let queues = PathRecorder()
        let runner = AppleEventMusicAppScriptRunner(
            prepare: {},
            execute: { source in
                seen.append(source)
                queues.append(String(cString: __dispatch_queue_get_label(nil)))
                return nil
            })

        try await runner.run("get name")
        try await runner.settle("get name")

        // One at a time on Music's own queue, waiting or not.
        XCTAssertEqual(queues.values, Array(repeating: "com.isaaclins.spotiglass.music-scripts", count: 2))
        XCTAssertTrue(
            seen.values[0].hasPrefix("with timeout of \(AppleEventMusicAppScriptRunner.eventTimeoutSeconds) seconds"))
        XCTAssertTrue(
            seen.values[1].hasPrefix("with timeout of \(AppleEventMusicAppScriptRunner.settleTimeoutSeconds) seconds"))
        XCTAssertGreaterThan(
            AppleEventMusicAppScriptRunner.settleTimeoutSeconds, AppleEventMusicAppScriptRunner.eventTimeoutSeconds)
    }
}

/// A Music whose change answers after the timeout: the edit script throws `MusicAppLateChange`
/// with `lateProgress`, and every settle script is recorded.
private final class LateChangeRunner: MusicAppScriptRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var settledScripts: [String] = []
    var lateProgress: String?
    var settleError: Error?
    var settled: [String] { lock.withLock { settledScripts } }

    func run(_ source: String) async throws -> String? {
        if let lateProgress { throw MusicAppLateChange(progress: lateProgress) }
        return "FE82FB07F4D3B512"
    }

    func settle(_ source: String) async throws -> String? {
        lock.withLock { settledScripts.append(source) }
        if let settleError { throw settleError }
        return nil
    }
}

// MARK: - Songs that are only in a playlist (#401)

/// 18P1's "Don't Stop The Music" and "S&M" are Apple Music songs in the playlist but not in the
/// library: the Music app finds 0 tracks with their persistent IDs in `library playlist 1`.
/// MusicKit lists them like library songs, without the date they were added.
final class AppleMusicPlaylistOnlySongTests: XCTestCase {
    private var lookup: MockLibraryLookup!
    private var cloud: MockCloudLibrary!
    private var musicApp: MockMusicApp!
    private var pending: AppleMusicPendingLibraryEdits!
    private var registry: AppleMusicSongReferenceRegistry!
    private var editor: AppleMusicLibraryEditor!
    private final class Clock: @unchecked Sendable { var now = Date() }
    private let clock = Clock()

    private let rowID = "-1192152853020385209"
    private let rowPersistentID = "EF749F4BE5C06047"
    private let playlistID = "-7585332124925747685"

    override func setUp() {
        super.setUp()
        lookup = MockLibraryLookup()
        cloud = MockCloudLibrary()
        musicApp = MockMusicApp()
        // In step with the editor's own `Date()`: XCTest makes every test's instance up front.
        clock.now = Date()
        pending = AppleMusicPendingLibraryEdits(now: { [clock] in clock.now })
        registry = AppleMusicSongReferenceRegistry(addedDate: { _ in nil })
        editor = AppleMusicLibraryEditor(
            lookup: RegistryBackedLookup(registry: registry, base: lookup),
            cloud: cloud, musicApp: musicApp, pending: pending, songReferences: registry
        )
        // Its library entry, as MusicKit encodes it under the cloud library ID.
        lookup.libraryIdentitiesByPersistentID[rowID] = AppleMusicSongIdentity(
            encoded: Data(
                #"{"id":"i.aJGod6dt36dmrrA","type":"library-songs","attributes":{"name":"Don't Stop The Music","playParams":{"catalogId":"1441154439","musicKit_persistentID":"-1192152853020385209","kind":"song","isLibrary":true,"id":"i.aJGod6dt36dmrrA","musicKit_libraryID":"i.aJGod6dt36dmrrA"}}}"#
                    .utf8)
        )
    }

    /// The row exactly as MusicKit listed it in 18P1 (its `libraryAddedDate` was nil).
    private func row() throws -> Song {
        let attributes =
            #""artistName":"Rihanna","albumName":"Good Girl Gone Bad: Reloaded","name":"Don't Stop The Music","durationInMillis":267080,"playParams":{"musicKit_persistentID":"-1192152853020385209","id":"-1192152853020385209","kind":"song","musicKit_databaseID":"785BA2D7E82AE547","isLibrary":true}"#
        let json =
            #"{"id":"-1192152853020385209","type":"songs","attributes":{\#(attributes)},"meta":{"musicKit_identifierSet":{"isLibrary":true,"dataSources":["localLibrary","legacyModel"],"deviceLocalID":{"databaseID":"785BA2D7E82AE547","value":"-1192152853020385209"},"type":"Song","id":"-1192152853020385209"}}}"#
        return try AppleMusicFixtures.decode(Song.self, json)
    }

    func testAPlaylistRowWithoutAnAddedDateIsNotLiked() async throws {
        registry.remember([.song(try row())], playlistID: playlistID)

        let statuses = try await editor.songStatuses(ids: [rowID])
        XCTAssertEqual(statuses, [false])
        XCTAssertEqual(cloud.reads, ["lovedSongIDs(library: catalog:1441154439)"], "asked by its catalog ID")
    }

    /// In the library isn't liked (#1268): "Poker Face" in 18P1 is in the library, and liked only
    /// while it carries the love.
    func testAPlaylistRowIsLikedOnlyWhenLoved() async throws {
        let added = AppleMusicSongReferenceRegistry(addedDate: { _ in Date(timeIntervalSince1970: 1_742_253_902) })
        editor = AppleMusicLibraryEditor(
            lookup: RegistryBackedLookup(registry: added, base: lookup),
            cloud: cloud, musicApp: musicApp, pending: pending, songReferences: added
        )
        added.remember([.song(try row())], playlistID: playlistID)

        let notLoved = try await editor.songStatuses(ids: [rowID])
        XCTAssertEqual(notLoved, [false])
        cloud.lovedIDs = ["1441154439"]
        let loved = try await editor.songStatuses(ids: [rowID])
        XCTAssertEqual(loved, [true])
    }

    func testLikingAPlaylistOnlySongSavesItByItsCatalogID() async throws {
        registry.remember([.song(try row())], playlistID: playlistID)

        try await editor.saveSongs(ids: [rowID])

        XCTAssertEqual(
            cloud.calls,
            [
                "addToLibrary(songs:1441154439 albums:)",
                "rate(love,1441154439,catalog)",
            ])
        XCTAssertEqual(editor.knownSongStatus(id: rowID), true, "the menu now offers Remove")
        let statuses = try await editor.songStatuses(ids: [rowID])
        XCTAssertEqual(statuses, [true])
    }

    func testUnlikingItAgainOnlyClearsTheLove() async throws {
        registry.remember([.song(try row())], playlistID: playlistID)
        try await editor.saveSongs(ids: [rowID])

        try await editor.removeSongs(ids: [rowID])

        XCTAssertEqual(musicApp.calls, [], "it stays in the library and in 18P1")
        XCTAssertEqual(cloud.calls.last, "rate(clear,1441154439,catalog)", "the like's love comes off again")
        XCTAssertEqual(pending.isLoved(["1441154439"]), false, "Liked Songs and search know it under its catalog ID")
        XCTAssertEqual(editor.knownSongStatus(id: rowID), false)
        let statuses = try await editor.songStatuses(ids: [rowID])
        XCTAssertEqual(statuses, [false])
    }

    /// A song I favourited in the Music app, listed in 18P1 under its persistent ID only. A real
    /// read of Favourite Songs lists it by its cloud library and catalog IDs, never that one, so
    /// the read alone must not mark the row as not liked: its other IDs are looked up, and the
    /// row knows them afterwards.
    func testAFavouriteListedInAPlaylistOnlyByItsMusicIDShowsLiked() async throws {
        registry.remember([.song(try row())], playlistID: playlistID)
        _ = pending.applied(
            toFavourites: [
                (
                    track: AppleMusicLibraryEditorTests.track(id: "i.aJGod6dt36dmrrA", name: "Don't Stop The Music"),
                    keys: Set(["i.aJGod6dt36dmrrA", "1441154439"])
                )
            ]
        )

        XCTAssertNil(editor.knownSongStatus(id: rowID), "the read can't tell by the Music ID alone")
        let statuses = try await editor.songStatuses(ids: [rowID])

        XCTAssertEqual(statuses, [true])
        XCTAssertEqual(cloud.reads, [], "Favourite Songs answers once the catalog ID is known")
        XCTAssertEqual(editor.knownSongStatus(id: rowID), true, "the row remembers its other IDs")
    }

    /// The pending like ends as soon as Liked Songs shows the song, long before 18P1 is read
    /// again: the row must not fall back to what its first read said.
    func testALikedRowStaysLikedOnceThePendingLikeEnds() async throws {
        registry.remember([.song(try row())], playlistID: playlistID)
        try await editor.saveSongs(ids: [rowID])

        _ = pending.applied(
            toFavourites: [
                (
                    track: AppleMusicLibraryEditorTests.track(id: "i.aJGod6dt36dmrrA", name: "Don't Stop The Music"),
                    keys: Set(["i.aJGod6dt36dmrrA", "1441154439"])
                )
            ]
        )

        XCTAssertEqual(editor.knownSongStatus(id: rowID), true, "Favourite Songs shows the like")
    }

    /// Liked from search, the song comes by its catalog ID; its 18P1 row, remembered under the
    /// persistent ID, must follow once the pending like ends.
    func testALikeFromSearchReachesThePlaylistRow() async throws {
        registry.remember([.song(try row())], playlistID: playlistID)
        lookup.songsByID["1441154439"] = AppleMusicSongReference(
            itemID: "1441154439", catalogID: "1441154439", cloudLibraryID: "i.aJGod6dt36dmrrA",
            musicAppPersistentID: rowPersistentID, isInLibrary: false,
            title: "Don't Stop The Music", artistName: "Rihanna", albumTitle: nil
        )

        try await editor.saveSongs(ids: ["1441154439"])
        _ = pending.applied(
            toFavourites: [
                (
                    track: AppleMusicLibraryEditorTests.track(id: "i.aJGod6dt36dmrrA", name: "Don't Stop The Music"),
                    keys: Set(["i.aJGod6dt36dmrrA", "1441154439"])
                )
            ]
        )

        XCTAssertEqual(editor.knownSongStatus(id: rowID), true)
    }

    // MARK: #1269: removing an album Music on this Mac doesn't have yet

    /// Music is asked again for a waiting album's songs only once the wait after the last try is
    /// over (#1284).
    private func waitForTheNextTry() {
        clock.now += AppleMusicPendingLibraryEdits.albumRemovalFirstRetryDelay
    }

    /// STORM - Single on 2026-12-19: added, removed a second later. The library on this Mac didn't
    /// list the album (its lookup found nothing), so the removal failed with "doesn't have this
    /// change yet" without ever asking Music. Now Music is asked for the album's songs by title,
    /// artist and album, added since the save.
    func testAnAlbumAddedMomentsAgoIsRemovedRightAway() async throws {
        lookup.catalogAlbumTracksByID["1830"] = [
            AppleMusicLibraryEditorTests.track(
                id: "31", name: "STORM", artist: "Travis Scott", album: "STORM - Single"),
            AppleMusicLibraryEditorTests.track(
                id: "32", name: "STORM (Instrumental)", artist: "Travis Scott", album: "STORM - Single"),
        ]
        try await editor.saveAlbums(ids: ["1830"])
        let savedAt = try XCTUnwrap(pending.savedAlbumRequestedAt("1830"))

        try await editor.removeAlbums(ids: ["1830"])

        XCTAssertEqual(
            musicApp.matches,
            [
                [
                    .metadata(name: "STORM", artist: "Travis Scott", album: "STORM - Single", addedSince: savedAt),
                    .metadata(
                        name: "STORM (Instrumental)", artist: "Travis Scott", album: "STORM - Single",
                        addedSince: savedAt),
                ]
            ])
        let statuses = try await editor.albumStatuses(ids: ["1830"])
        XCTAssertEqual(statuses, [false])
        XCTAssertTrue(pending.isRemoved(["31"]) && pending.isRemoved(["32"]), "the library's lists follow")
        XCTAssertFalse(editor.albumRemovalIsWaitingForMusic(id: "1830"))
    }

    /// Grand Theft Auto VI: The Album on 2026-12-19: added through Wax, and three minutes later
    /// Music on this Mac still didn't have it, so three removals in a row failed. When Music
    /// can't find the songs yet, the removal is taken now: the button and the library's lists
    /// follow at once, and Music removes the songs once it has them.
    func testAnAlbumMusicDoesNotHaveYetIsRemovedOnceMusicHasIt() async throws {
        lookup.catalogAlbumTracksByID["6812476961"] = [
            AppleMusicLibraryEditorTests.track(
                id: "41", name: "Flower In A Hurricane", artist: "Justice", album: "Grand Theft Auto VI: The Album"),
            AppleMusicLibraryEditorTests.track(
                id: "42", name: "RHYNO", artist: "Travis Scott", album: "Grand Theft Auto VI: The Album"),
        ]
        try await editor.saveAlbums(ids: ["6812476961"])
        musicApp.error = AppleMusicLibraryEditError.notInMusicYet

        try await editor.removeAlbums(ids: ["6812476961"])
        try await editor.removeAlbums(ids: ["6812476961"])

        XCTAssertTrue(editor.albumRemovalIsWaitingForMusic(id: "6812476961"))
        XCTAssertTrue(pending.isRemovedAlbum("6812476961"), "the button shows it removed")
        let songStatuses = try await editor.songStatuses(ids: ["41", "42"])
        XCTAssertEqual(songStatuses, [false, false], "and the song marks")
        // The library on this Mac lists the songs before Music has removed them: they stay out.
        let listed = [
            AppleMusicLibraryEditorTests.track(id: "41", name: "Flower In A Hurricane"),
            AppleMusicLibraryEditorTests.track(id: "42", name: "RHYNO"),
        ]
        XCTAssertTrue(listed.allSatisfy { pending.isRemoved([$0.id]) }, "the library's lists leave them out")

        musicApp.error = nil
        waitForTheNextTry()
        await editor.finishAlbumRemovals()

        XCTAssertEqual(musicApp.matches.map(\.count), [2], "Music is asked once, for both songs")
        let statuses = try await editor.albumStatuses(ids: ["6812476961"])
        XCTAssertEqual(statuses, [false])
        XCTAssertFalse(editor.albumRemovalIsWaitingForMusic(id: "6812476961"))
    }

    /// An album the library on this Mac lists whose songs the open Music app hasn't loaded yet
    /// waits the same way instead of failing on every try.
    func testAnAlbumOnThisMacThatMusicCantFindYetWaitsForMusic() async throws {
        lookup.albumsByID["-24"] = AppleMusicAlbumReference(
            itemID: "-24", catalogID: "1440", isInLibrary: true,
            librarySongs: [
                AppleMusicLibraryEditorTests.librarySong("i.1", catalog: "11", persistent: "000000000000000A")
            ])
        musicApp.error = AppleMusicLibraryEditError.notInMusicYet

        try await editor.removeAlbums(ids: ["-24"])

        XCTAssertTrue(editor.albumRemovalIsWaitingForMusic(id: "-24"))
        musicApp.error = nil
        waitForTheNextTry()
        await editor.finishAlbumRemovals()
        XCTAssertEqual(musicApp.calls, ["removeFromLibrary([persistentID(\"000000000000000A\")])"])
    }

    /// Finishing a waiting removal never opens Music: only an edit the user makes does.
    func testAWaitingRemovalIsNotFinishedWhileMusicIsClosed() async throws {
        lookup.catalogAlbumTracksByID["1830"] = [AppleMusicLibraryEditorTests.track(id: "31", name: "STORM")]
        try await editor.saveAlbums(ids: ["1830"])
        musicApp.error = AppleMusicLibraryEditError.notInMusicYet
        try await editor.removeAlbums(ids: ["1830"])
        musicApp.error = nil
        musicApp.isRunning = false

        waitForTheNextTry()
        await editor.finishAlbumRemovals()

        XCTAssertEqual(musicApp.calls, [])
        XCTAssertTrue(editor.albumRemovalIsWaitingForMusic(id: "1830"))
    }

    /// Adding the album again ends the wait: Music must not remove what was just added back.
    func testAddingAnAlbumAgainEndsItsWaitingRemoval() async throws {
        lookup.catalogAlbumTracksByID["1830"] = [AppleMusicLibraryEditorTests.track(id: "31", name: "STORM")]
        try await editor.saveAlbums(ids: ["1830"])
        musicApp.error = AppleMusicLibraryEditError.notInMusicYet
        try await editor.removeAlbums(ids: ["1830"])

        try await editor.saveAlbums(ids: ["1830"])

        XCTAssertFalse(editor.albumRemovalIsWaitingForMusic(id: "1830"))
        let statuses = try await editor.albumStatuses(ids: ["1830"])
        XCTAssertEqual(statuses, [true])
    }

    /// Adding an album back while a finishing pass removes an earlier one: the pass skips it,
    /// so Music doesn't take out what was just added again.
    func testAnAlbumAddedBackDuringAFinishingPassIsNotRemoved() async throws {
        lookup.catalogAlbumTracksByID["1830"] = [AppleMusicLibraryEditorTests.track(id: "31", name: "STORM")]
        lookup.catalogAlbumTracksByID["1840"] = [AppleMusicLibraryEditorTests.track(id: "41", name: "RHYNO")]
        try await editor.saveAlbums(ids: ["1830", "1840"])
        musicApp.error = AppleMusicLibraryEditError.notInMusicYet
        try await editor.removeAlbums(ids: ["1830"])
        try await editor.removeAlbums(ids: ["1840"])
        musicApp.error = nil
        let editor = try XCTUnwrap(self.editor)
        var addedBack = ""
        // Whichever album the pass takes first, the other one is added back meanwhile.
        musicApp.whileRemoving = { tracks in
            guard case .metadata(let name, _, _, _) = tracks.first else { return }
            addedBack = name == "STORM" ? "1840" : "1830"
            try await editor.saveAlbums(ids: [addedBack])
        }

        waitForTheNextTry()
        await editor.finishAlbumRemovals()

        XCTAssertEqual(musicApp.matches.map(\.count), [1], "only the album still removed goes to Music")
        XCTAssertFalse(editor.albumRemovalIsWaitingForMusic(id: addedBack))
        let statuses = try await editor.albumStatuses(ids: [addedBack])
        XCTAssertEqual(statuses, [true])
    }

    /// Adding the same album back while Music removes it: the save waits until Music is done,
    /// then adds the album again, so it ends up in the library as asked.
    func testAddingTheAlbumBackWhileMusicRemovesItWaitsForMusic() async throws {
        lookup.catalogAlbumTracksByID["1830"] = [AppleMusicLibraryEditorTests.track(id: "31", name: "STORM")]
        try await editor.saveAlbums(ids: ["1830"])
        musicApp.error = AppleMusicLibraryEditError.notInMusicYet
        try await editor.removeAlbums(ids: ["1830"])
        musicApp.error = nil
        cloud.calls = []
        let editor = try XCTUnwrap(self.editor)
        let cloud = try XCTUnwrap(self.cloud)
        var save: Task<Void, Error>?
        musicApp.whileRemoving = { _ in
            save = Task { try await editor.saveAlbums(ids: ["1830"]) }
            // Every chance for the save to go out while Music still removes the album.
            for _ in 0..<1000 where cloud.calls.isEmpty { await Task.yield() }
            XCTAssertEqual(cloud.calls, [], "the save waits for Music")
        }

        waitForTheNextTry()
        await editor.finishAlbumRemovals()
        try await XCTUnwrap(save).value

        XCTAssertEqual(musicApp.matches.count, 1)
        XCTAssertEqual(cloud.calls, ["addToLibrary(songs: albums:1830)"], "added again after Music removed it")
        XCTAssertFalse(editor.albumRemovalIsWaitingForMusic(id: "1830"))
        let statuses = try await editor.albumStatuses(ids: ["1830"])
        XCTAssertEqual(statuses, [true])
    }

    /// GTA again: a Liked Songs read before the album reaches this Mac doesn't list its songs.
    /// That must not end the removal: once the library lists them, the library's lists and the
    /// song marks still leave them out until Music has removed them.
    func testAWaitingRemovalOutlastsACompleteReadThatDoesntListTheSongsYet() async throws {
        lookup.catalogAlbumTracksByID["6812476961"] = [
            AppleMusicLibraryEditorTests.track(
                id: "41", name: "Flower In A Hurricane", artist: "Justice", album: "Grand Theft Auto VI: The Album")
        ]
        try await editor.saveAlbums(ids: ["6812476961"])
        musicApp.error = AppleMusicLibraryEditError.notInMusicYet
        try await editor.removeAlbums(ids: ["6812476961"])

        XCTAssertEqual(pending.applied(toFavourites: []).map(\.id), [])

        XCTAssertTrue(pending.hasPendingSongs, "reads keep laying the removal over the library")
        XCTAssertTrue(pending.isRemoved(["41"]))
        let songStatuses = try await editor.songStatuses(ids: ["41"])
        XCTAssertEqual(songStatuses, [false])
    }

    /// GTA once more, in a long session: the album waits for Music, then more than 500 other songs
    /// and albums are removed. The waiting album's songs are the oldest removals, and dropping the
    /// oldest over the limit must not bring them back into the library's lists and song marks, or
    /// the album back as added (#1282).
    func testAWaitingRemovalOutlastsMoreThanTheLimitOfOtherRemovals() async throws {
        final class Clock: @unchecked Sendable { var now = Date() }
        let clock = Clock()
        pending = AppleMusicPendingLibraryEdits(now: { clock.now })
        editor = AppleMusicLibraryEditor(
            lookup: lookup, cloud: cloud, musicApp: musicApp, pending: pending,
            songReferences: AppleMusicSongReferenceRegistry())
        lookup.catalogAlbumTracksByID["6812476961"] = [
            AppleMusicLibraryEditorTests.track(
                id: "41", name: "Flower In A Hurricane", artist: "Justice", album: "Grand Theft Auto VI: The Album"),
            AppleMusicLibraryEditorTests.track(
                id: "42", name: "RHYNO", artist: "Travis Scott", album: "Grand Theft Auto VI: The Album"),
        ]
        try await editor.saveAlbums(ids: ["6812476961"])
        musicApp.error = AppleMusicLibraryEditError.notInMusicYet
        try await editor.removeAlbums(ids: ["6812476961"])
        XCTAssertTrue(editor.albumRemovalIsWaitingForMusic(id: "6812476961"))

        for index in 0...AppleMusicPendingLibraryEdits.maxEntries {
            clock.now += 1
            pending.recordRemovedSong(["other-song-\(index)"])
            pending.recordRemovedAlbum("other-album-\(index)")
        }

        XCTAssertFalse(pending.isRemoved(["other-song-0"]), "the oldest other removal makes room")
        XCTAssertTrue(pending.isRemoved(["41"]) && pending.isRemoved(["42"]), "the library's lists leave them out")
        let songStatuses = try await editor.songStatuses(ids: ["41", "42"])
        XCTAssertEqual(songStatuses, [false, false], "the song marks stay off")
        let listed = [
            AppleMusicLibraryEditorTests.track(id: "41", name: "Flower In A Hurricane"),
            AppleMusicLibraryEditorTests.track(id: "7", name: "Kept"),
        ]
        XCTAssertEqual(
            pending.applied(toPlaylistTracks: listed.map { ($0, [$0.id]) }, playlistID: "p.mix").map(\.id), ["7"],
            "a playlist leaves the album's song out")
        XCTAssertTrue(pending.isRemovedAlbum("6812476961"), "the album still shows removed")
        XCTAssertFalse(pending.isRemovedAlbum("other-album-0"))
        XCTAssertTrue(editor.albumRemovalIsWaitingForMusic(id: "6812476961"))
    }

    /// Waiting removals that already hold more songs than the limit don't take the room of newer
    /// ones: another album that waits for Music, and a song removed after it, still show removed
    /// (#1282).
    func testWaitingRemovalsOverTheLimitLeaveRoomForNewerRemovals() async throws {
        lookup.catalogAlbumTracksByID["big-album"] = (0...AppleMusicPendingLibraryEdits.maxEntries).map {
            AppleMusicLibraryEditorTests.track(id: "big-\($0)", name: "Track \($0)", album: "Big Album")
        }
        lookup.catalogAlbumTracksByID["6812476961"] = [
            AppleMusicLibraryEditorTests.track(
                id: "41", name: "Flower In A Hurricane", artist: "Justice", album: "Grand Theft Auto VI: The Album"),
            AppleMusicLibraryEditorTests.track(
                id: "42", name: "RHYNO", artist: "Travis Scott", album: "Grand Theft Auto VI: The Album"),
        ]
        try await editor.saveAlbums(ids: ["big-album", "6812476961"])
        musicApp.error = AppleMusicLibraryEditError.notInMusicYet
        try await editor.removeAlbums(ids: ["big-album"])
        try await editor.removeAlbums(ids: ["6812476961"])
        pending.recordRemovedSong(["other-song"])

        XCTAssertTrue(editor.albumRemovalIsWaitingForMusic(id: "big-album"))
        XCTAssertTrue(editor.albumRemovalIsWaitingForMusic(id: "6812476961"))
        XCTAssertTrue(pending.isRemoved(["big-0"]), "the first waiting album's songs stay removed")
        XCTAssertTrue(pending.isRemoved(["41"]) && pending.isRemoved(["42"]), "the newer waiting album's too")
        XCTAssertTrue(pending.isRemoved(["other-song"]), "and a song removed after them")
        let songStatuses = try await editor.songStatuses(ids: ["41", "42"])
        XCTAssertEqual(songStatuses, [false, false])
    }

    /// A removal shown as done stays done: it is kept when Wax quits, read back for the same
    /// Apple Account (never for another), and outlasts the 12 hours other edits wait.
    func testAWaitingRemovalIsKeptAcrossLaunchesForItsAccount() throws {
        final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_000_000) }
        let clock = Clock()
        let suite = "wax-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let keys: Set<String> = ["41", "flower in a hurricane|justice"]
        let removal = AlbumAwaitingRemoval(
            albumID: "6812476961",
            songs: [
                .metadata(
                    name: "Flower In A Hurricane", artist: "Justice", album: "Grand Theft Auto VI: The Album",
                    addedSince: clock.now)
            ],
            keys: [keys], at: clock.now)
        let first = AppleMusicPendingLibraryEdits(now: { clock.now }, defaults: defaults)
        first.belong(toAccount: "account-a")
        first.recordRemovedSong(keys)
        first.recordRemovedAlbum("6812476961")
        first.recordAlbumAwaitingRemoval(removal)

        let relaunched = AppleMusicPendingLibraryEdits(now: { clock.now }, defaults: defaults)
        XCTAssertFalse(relaunched.isAlbumRemovalAwaitingMusic("6812476961"), "not before the account is known")
        relaunched.belong(toAccount: "account-a")
        XCTAssertEqual(relaunched.albumRemovalsDueForATry, [removal])
        XCTAssertFalse(relaunched.isAlbumRemovalStuck("6812476961"), "just removed")
        clock.now += 13 * 60 * 60
        XCTAssertTrue(relaunched.isAlbumRemovalAwaitingMusic("6812476961"))
        // #1284: kept because Music didn't have the songs, it says so while Music stays closed.
        XCTAssertTrue(relaunched.isAlbumRemovalStuck("6812476961"), "stuck without a try since the launch")
        XCTAssertTrue(relaunched.isRemoved(["41"]), "its songs stay removed")
        XCTAssertTrue(relaunched.isRemovedAlbum("6812476961"), "and the album")

        let otherAccount = AppleMusicPendingLibraryEdits(now: { clock.now }, defaults: defaults)
        otherAccount.belong(toAccount: "account-b")
        XCTAssertEqual(otherAccount.albumRemovalsDueForATry, [])
        XCTAssertNil(defaults.data(forKey: AppleMusicPendingLibraryEdits.albumRemovalsDefaultsKey))
    }

    /// A removal made before Wax knew the account is kept once it knows it.
    func testARemovalMadeBeforeTheAccountIsKnownIsKeptOnceItIs() throws {
        let suite = "wax-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let removal = AlbumAwaitingRemoval(
            albumID: "1830", songs: [.persistentID("000000000000000A")], keys: [["31"]], at: Date())
        let pending = AppleMusicPendingLibraryEdits(defaults: defaults)
        pending.recordAlbumAwaitingRemoval(removal)
        XCTAssertNil(defaults.data(forKey: AppleMusicPendingLibraryEdits.albumRemovalsDefaultsKey))

        pending.belong(toAccount: "account-a")

        let relaunched = AppleMusicPendingLibraryEdits(defaults: defaults)
        relaunched.belong(toAccount: "account-a")
        XCTAssertEqual(relaunched.albumRemovalsDueForATry, [removal])
    }

    /// Signing out of Music forgets the kept removals: another account must never have them
    /// carried out in its library.
    func testSigningOutForgetsTheKeptRemovals() throws {
        let suite = "wax-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let pending = AppleMusicPendingLibraryEdits(defaults: defaults)
        pending.belong(toAccount: "account-a")
        pending.recordAlbumAwaitingRemoval(
            AlbumAwaitingRemoval(
                albumID: "1830", songs: [.persistentID("000000000000000A")], keys: [["31"]], at: Date()))
        XCTAssertNotNil(defaults.data(forKey: AppleMusicPendingLibraryEdits.albumRemovalsDefaultsKey))

        pending.forgetAccount()

        XCTAssertNil(defaults.data(forKey: AppleMusicPendingLibraryEdits.albumRemovalsDefaultsKey))
    }

    /// Saving an album the library already had sends no request, so Music adds nothing after it:
    /// removing it isn't matched by songs added since then (it would wait forever), it says the
    /// album's songs aren't on this Mac.
    func testAnAlbumSavedWithoutARequestIsNotTreatedAsJustAdded() async throws {
        lookup.albumsByID["-24"] = AppleMusicAlbumReference(
            itemID: "-24", catalogID: "1440", isInLibrary: true, librarySongs: [])
        try await editor.saveAlbums(ids: ["-24"])
        XCTAssertNil(pending.savedAlbumRequestedAt("-24"))

        await assertThrowsEditError(.albumNotOnThisMac) {
            try await self.editor.removeAlbums(ids: ["-24"])
        }
        XCTAssertFalse(editor.albumRemovalIsWaitingForMusic(id: "-24"))
    }

    /// Music finishes a removal that waited longer than the 12 hours other edits last: the album
    /// still shows removed while this Mac's library catches up, and adding it then sends the add.
    func testARemovalFinishedAfterALongWaitKeepsTheAlbumRemoved() async throws {
        final class Clock: @unchecked Sendable { var now = Date() }
        let clock = Clock()
        pending = AppleMusicPendingLibraryEdits(now: { clock.now })
        editor = AppleMusicLibraryEditor(
            lookup: lookup, cloud: cloud, musicApp: musicApp, pending: pending,
            songReferences: AppleMusicSongReferenceRegistry())
        lookup.catalogAlbumTracksByID["1830"] = [AppleMusicLibraryEditorTests.track(id: "31", name: "STORM")]
        try await editor.saveAlbums(ids: ["1830"])
        musicApp.error = AppleMusicLibraryEditError.notInMusicYet
        try await editor.removeAlbums(ids: ["1830"])
        musicApp.error = nil
        clock.now += 13 * 60 * 60

        await editor.finishAlbumRemovals()
        // This Mac's library still lists the album Music just took out.
        lookup.albumsByID["1830"] = AppleMusicAlbumReference(
            itemID: "1830", catalogID: "1830", isInLibrary: true, librarySongs: [])

        let statuses = try await editor.albumStatuses(ids: ["1830"])
        XCTAssertEqual(statuses, [false])
        cloud.calls = []
        try await editor.saveAlbums(ids: ["1830"])
        XCTAssertEqual(cloud.calls, ["addToLibrary(songs: albums:1830)"])
    }

    /// #1284: an album added and removed again while Music on this Mac doesn't have it, and Music
    /// never gets it (Sync Library turned off after the add). Every album check and Liked Songs
    /// read asked Music for the missing songs again, all day, and the album stayed shown as
    /// removed with no word. Now the tries back off, and after an hour the removal says it's
    /// stuck, until Music has the songs after all.
    func testAWaitingRemovalMusicNeverGetsBacksOffAndSaysItIsStuck() async throws {
        lookup.catalogAlbumTracksByID["6812476961"] = [
            AppleMusicLibraryEditorTests.track(
                id: "41", name: "Flower In A Hurricane", artist: "Justice", album: "Grand Theft Auto VI: The Album")
        ]
        try await editor.saveAlbums(ids: ["6812476961"])
        musicApp.error = AppleMusicLibraryEditError.notInMusicYet
        try await editor.removeAlbums(ids: ["6812476961"])
        XCTAssertEqual(musicApp.removeFromLibraryTries, 1)

        // A check every 10 seconds for the first minute: Music isn't asked again yet.
        for _ in 0..<5 {
            clock.now += 10
            await editor.finishAlbumRemovals()
        }
        XCTAssertEqual(musicApp.removeFromLibraryTries, 1, "no try before the first wait is over")
        XCTAssertFalse(editor.albumRemovalIsStuck(id: "6812476961"), "not stuck after a minute")

        // A check every 10 seconds for the rest of the day.
        var stuckAfter: TimeInterval?
        let start = clock.now
        for _ in 0..<(24 * 60 * 6) {
            clock.now += 10
            await editor.finishAlbumRemovals()
            if stuckAfter == nil, editor.albumRemovalIsStuck(id: "6812476961") {
                stuckAfter = clock.now.timeIntervalSince(start)
            }
        }
        // 1, 2, 4, 8, 16 and 32 minutes, then hourly: 29 tries in a day, not 8,640.
        XCTAssertEqual(musicApp.removeFromLibraryTries, 29)
        XCTAssertEqual(musicApp.calls, [], "Music never had the songs")
        XCTAssertTrue(editor.albumRemovalIsWaitingForMusic(id: "6812476961"))
        XCTAssertTrue(pending.isRemovedAlbum("6812476961"), "it still shows removed")
        XCTAssertEqual(
            try XCTUnwrap(stuckAfter), AppleMusicPendingLibraryEdits.albumRemovalStuckAfter, accuracy: 120,
            "stuck an hour after the removal")

        // Sync Library on again: Music gets the album and the next try removes it.
        musicApp.error = nil
        clock.now += AppleMusicPendingLibraryEdits.albumRemovalLongestRetryDelay
        await editor.finishAlbumRemovals()
        XCTAssertEqual(musicApp.matches.count, 1)
        XCTAssertFalse(editor.albumRemovalIsWaitingForMusic(id: "6812476961"))
        XCTAssertFalse(editor.albumRemovalIsStuck(id: "6812476961"))
    }

    /// Adding the album back fails: it stays removed, so its removal still waits for Music.
    func testAFailedAddKeepsTheWaitingRemoval() async throws {
        lookup.catalogAlbumTracksByID["1830"] = [AppleMusicLibraryEditorTests.track(id: "31", name: "STORM")]
        try await editor.saveAlbums(ids: ["1830"])
        musicApp.error = AppleMusicLibraryEditError.notInMusicYet
        try await editor.removeAlbums(ids: ["1830"])
        cloud.addError = AppleMusicLibraryEditError.requestFailed

        await assertThrowsEditError(.requestFailed) {
            try await self.editor.saveAlbums(ids: ["1830"])
        }

        XCTAssertTrue(editor.albumRemovalIsWaitingForMusic(id: "1830"))
        let statuses = try await editor.albumStatuses(ids: ["1830"])
        XCTAssertEqual(statuses, [false])
    }

    /// #1284: adding a stuck album back fails. It stays removed, still says it's stuck, and keeps
    /// its wait for the next try instead of asking Music again at once.
    func testAFailedAddKeepsAStuckRemovalStuckAndItsWait() async throws {
        lookup.catalogAlbumTracksByID["1830"] = [AppleMusicLibraryEditorTests.track(id: "31", name: "STORM")]
        try await editor.saveAlbums(ids: ["1830"])
        musicApp.error = AppleMusicLibraryEditError.notInMusicYet
        try await editor.removeAlbums(ids: ["1830"])
        for _ in 0..<(70 * 6) {
            clock.now += 10
            await editor.finishAlbumRemovals()
        }
        XCTAssertTrue(editor.albumRemovalIsStuck(id: "1830"))
        let tries = musicApp.removeFromLibraryTries
        cloud.addError = AppleMusicLibraryEditError.requestFailed

        await assertThrowsEditError(.requestFailed) {
            try await self.editor.saveAlbums(ids: ["1830"])
        }

        XCTAssertTrue(editor.albumRemovalIsStuck(id: "1830"), "still stuck")
        clock.now += 10
        await editor.finishAlbumRemovals()
        XCTAssertEqual(musicApp.removeFromLibraryTries, tries, "no try before its wait is over")
    }

    /// The same failed add after the removal waited more than 12 hours, with this Mac's library
    /// listing the album and its song: the songs stay out of the library's lists.
    func testAFailedAddAfterALongWaitKeepsTheSongsRemoved() async throws {
        final class Clock: @unchecked Sendable { var now = Date() }
        let clock = Clock()
        pending = AppleMusicPendingLibraryEdits(now: { clock.now })
        editor = AppleMusicLibraryEditor(
            lookup: lookup, cloud: cloud, musicApp: musicApp, pending: pending,
            songReferences: AppleMusicSongReferenceRegistry())
        lookup.catalogAlbumTracksByID["1830"] = [AppleMusicLibraryEditorTests.track(id: "31", name: "STORM")]
        try await editor.saveAlbums(ids: ["1830"])
        musicApp.error = AppleMusicLibraryEditError.notInMusicYet
        try await editor.removeAlbums(ids: ["1830"])
        clock.now += 13 * 60 * 60
        lookup.albumsByID["1830"] = AppleMusicAlbumReference(
            itemID: "1830", catalogID: "1830", isInLibrary: true, librarySongs: [])
        cloud.addError = AppleMusicLibraryEditError.requestFailed

        await assertThrowsEditError(.requestFailed) {
            try await self.editor.saveAlbums(ids: ["1830"])
        }

        XCTAssertTrue(pending.isRemoved(["31"]))
        let statuses = try await editor.albumStatuses(ids: ["1830"])
        XCTAssertEqual(statuses, [false])
    }

    /// Music signs out while the add is on its way, and the add fails: the old account's removal
    /// is never put back into the next account's edits.
    func testAFailedAddDoesNotBringARemovalIntoAnotherAccount() async throws {
        lookup.catalogAlbumTracksByID["1830"] = [AppleMusicLibraryEditorTests.track(id: "31", name: "STORM")]
        try await editor.saveAlbums(ids: ["1830"])
        musicApp.error = AppleMusicLibraryEditError.notInMusicYet
        try await editor.removeAlbums(ids: ["1830"])
        let pending = try XCTUnwrap(self.pending)
        cloud.whileAdding = { pending.forgetAccount() }
        cloud.addError = AppleMusicLibraryEditError.requestFailed

        await assertThrowsEditError(.requestFailed) {
            try await self.editor.saveAlbums(ids: ["1830"])
        }

        XCTAssertFalse(editor.albumRemovalIsWaitingForMusic(id: "1830"))
        XCTAssertFalse(pending.isRemovedAlbum("1830"))
    }

    /// An album with no songs on this Mac that wasn't added from here (Sync Library off, not
    /// synced) says what stops it instead of "try again in a minute".
    func testAnAlbumNotOnThisMacSaysSoInsteadOfTryAgain() async throws {
        await assertThrowsEditError(.albumNotOnThisMac) {
            try await self.editor.removeAlbums(ids: ["1830"])
        }
        XCTAssertEqual(musicApp.calls, [])
        XCTAssertNotEqual(
            AppleMusicLibraryEditError.albumNotOnThisMac.localizedDescription,
            AppleMusicLibraryEditError.notInMusicYet.localizedDescription)
    }

    /// Removing the album takes the song out of the library; its remembered row follows, so
    /// it doesn't read as liked once the pending removal ends.
    func testRemovingAnAlbumReachesItsRememberedRows() async throws {
        let librarySong = AppleMusicSongReference(
            itemID: "-5", catalogID: "51", musicAppPersistentID: "FFFFFFFFFFFFFFFB", isInLibrary: true,
            title: "Kept", artistName: "Rihanna", albumTitle: "Good Girl Gone Bad: Reloaded"
        )
        registry.remember(librarySong)
        lookup.albumsByID["-7"] = AppleMusicAlbumReference(
            itemID: "-7", catalogID: "70", isInLibrary: true, librarySongs: [librarySong])

        try await editor.removeAlbums(ids: ["-7"])

        XCTAssertEqual(registry.reference(for: "-5")?.isInLibrary, false)
    }

    func testAPlaylistOnlySongWithoutALibraryEntryIsNotLikedBlindly() async throws {
        lookup.libraryIdentitiesByPersistentID = [:]
        registry.remember([.song(try row())], playlistID: playlistID)

        await assertThrowsEditError(.notEditable) {
            try await self.editor.saveSongs(ids: [self.rowID])
        }
        XCTAssertEqual(cloud.calls, [])
    }

    func testRemovingAnAlbumLeavesOutItsSongsThatAreOnlyInAPlaylist() async throws {
        lookup.albumsByID["l.album"] = AppleMusicAlbumReference(
            itemID: "l.album", catalogID: nil, isInLibrary: true,
            librarySongs: [
                AppleMusicSongReference(itemID: "1", musicAppPersistentID: "0000000000000001", isInLibrary: true),
                AppleMusicSongReference(itemID: rowID, musicAppPersistentID: rowPersistentID, isInLibrary: false),
            ]
        )

        try await editor.removeAlbums(ids: ["l.album"])

        XCTAssertEqual(musicApp.calls, ["removeFromLibrary([persistentID(\"0000000000000001\")])"])
    }

    /// Liked moments ago, the playlist-only song has no added date yet; removing its album must
    /// take it out too, not leave it liked.
    func testRemovingAnAlbumTakesOutASongLikedMomentsAgo() async throws {
        registry.remember([.song(try row())], playlistID: playlistID)
        try await editor.saveSongs(ids: [rowID])
        lookup.albumsByID["l.album"] = AppleMusicAlbumReference(
            itemID: "l.album", catalogID: nil, isInLibrary: true,
            librarySongs: [
                AppleMusicSongReference(itemID: "1", musicAppPersistentID: "0000000000000001", isInLibrary: true),
                AppleMusicSongReference(itemID: rowID, musicAppPersistentID: rowPersistentID, isInLibrary: false),
            ]
        )

        try await editor.removeAlbums(ids: ["l.album"])

        XCTAssertEqual(
            musicApp.calls,
            ["removeFromLibrary([persistentID(\"0000000000000001\"), persistentID(\"\(rowPersistentID)\")])"])
    }
}

/// The live lookup's order for a row it can't find by ID: what the playlist read remembered.
private final class RegistryBackedLookup: AppleMusicLibraryLookup, @unchecked Sendable {
    let registry: AppleMusicSongReferenceRegistry
    let base: MockLibraryLookup

    init(registry: AppleMusicSongReferenceRegistry, base: MockLibraryLookup) {
        self.registry = registry
        self.base = base
    }

    func songs(ids: [String]) async throws -> [AppleMusicSongReference] {
        let fallback = try await base.songs(ids: ids)
        return zip(ids, fallback).map { registry.reference(for: $0) ?? $1 }
    }

    func catalogTracks(ids: [String]) async throws -> [MusicTrack] { try await base.catalogTracks(ids: ids) }
    func catalogAlbumTracks(albumIDs: [String]) async throws -> [CatalogAlbumTracks] {
        try await base.catalogAlbumTracks(albumIDs: albumIDs)
    }
    func albums(ids: [String]) async throws -> [AppleMusicAlbumReference] { try await base.albums(ids: ids) }
    func playlist(id: String) async throws -> AppleMusicPlaylistReference? { try await base.playlist(id: id) }
    func libraryIdentity(of reference: AppleMusicSongReference) async throws -> AppleMusicSongIdentity? {
        try await base.libraryIdentity(of: reference)
    }
}

// MARK: - #393: edits on the same song that cross before MusicKit catches up

/// Additions and removals of one song in one playlist, made through the browser and read back
/// while the library on this Mac lags: every read shows the copies the edits leave, in order.
final class AppleMusicCrossingPlaylistEditsTests: XCTestCase {
    private var lookup: MockLibraryLookup!
    private var editor: AppleMusicLibraryEditor!
    private var pending: AppleMusicPendingLibraryEdits!
    private var source: EditTestContentSource!
    private var provider: AppleMusicBrowsingProvider!
    private var musicApp: MockMusicApp!
    private final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 0) }
    private let clock = Clock()

    private let playlistID = "-107247429512612591"
    private let songA = "-3017376107758730008"
    private let songB = "-3017376107758730009"

    override func setUp() {
        super.setUp()
        lookup = MockLibraryLookup()
        let cloud = MockCloudLibrary()
        cloud.playlists = [AppleMusicCloudPlaylist(id: "p.test", name: "Spotiglass test")]
        musicApp = MockMusicApp()
        pending = AppleMusicPendingLibraryEdits(now: { [clock] in clock.now })
        editor = AppleMusicLibraryEditor(
            lookup: lookup, cloud: cloud, musicApp: musicApp, pending: pending,
            songReferences: AppleMusicSongReferenceRegistry()
        )
        lookup.playlistsByID[playlistID] = AppleMusicPlaylistReference(
            name: "Spotiglass test", musicAppPersistentID: "FE82FB07F4D3B511")
        // A library song: the playlist lists it under its persistent ID, the API adds it by its
        // catalog ID, and the added copy shows as the catalog song until the library has it.
        lookup.songsByID[songA] = AppleMusicSongReference(
            itemID: songA, catalogID: "506650076",
            musicAppPersistentID: AppleMusicLibraryEditor.musicAppPersistentID(fromMusicKitID: songA),
            isInLibrary: true, title: "A", artistName: "Santigold"
        )
        lookup.songsByID["506650076"] = lookup.songsByID[songA]
        lookup.catalogTracksByID["506650076"] = AppleMusicLibraryEditorTests.track(
            id: "506650076", name: "A", artist: "Santigold")
        source = EditTestContentSource()
        provider = AppleMusicBrowsingProvider(source: source, editor: editor)
    }

    private func library(_ names: String...) throws {
        source.tracksByPlaylistID[playlistID] = try names.map { name in
            .song(
                try AppleMusicFixtures.song(
                    id: name == "A" ? songA : (name == "B" ? songB : "-3017376107758730010"), title: name,
                    artist: "Santigold",
                    catalogID: name == "A" ? "506650076" : (name == "B" ? "506650077" : "506650078")
                ))
        }
    }

    private func shown() async throws -> [String] {
        try await provider.playlistTracks(playlistID: playlistID, limit: 100, maxPages: 1).compactMap { item in
            guard case .track(let track) = item.content else { return nil }
            return track.name
        }
    }

    private func expectShown(_ names: [String], _ message: String = "", line: UInt = #line) async throws {
        let shown = try await shown()
        XCTAssertEqual(shown, names, message, line: line)
    }

    private func add(_ id: String) async throws {
        try await provider.addTracksToPlaylist(playlistID: playlistID, uris: ["applemusic:song:\(id)"])
    }

    private func remove(_ id: String, at position: Int) async throws {
        try await provider.removeTracksFromPlaylist(
            playlistID: playlistID,
            items: [MusicPlaylistTrackRemoval(uri: "applemusic:song:\(id)", positions: [position])],
            snapshotID: nil
        )
    }

    /// A song added on another device before the library lists my add keeps my add shown.
    func testASongAddedElsewhereKeepsAPendingAdd() async throws {
        try library("B")
        try await add(songA)
        try await expectShown(["B", "A"])
        // C arrives from another device before this Mac lists our API addition of A.
        try library("B", "C")
        try await expectShown(["B", "C", "A"], "C must not discard our successful add of A")
        try await expectShown(["B", "C", "A"], "the next read must still include A")
    }

    /// Sequence 1 of #393: in [A, B] I add another A, then remove the first A before MusicKit
    /// lists the addition. The playlist is [B, A], whichever of the edits the read has.
    func testAddingASecondCopyThenRemovingTheFirstShowsBThenA() async throws {
        try library("A", "B")
        try await add(songA)
        try await expectShown(["A", "B", "A"])

        try await remove(songA, at: 0)

        try await expectShown(["B", "A"], "a read from before both edits")
        try library("A", "B", "A")
        try await expectShown(["B", "A"], "a read with the addition only")
        try library("B", "A")
        try await expectShown(["B", "A"], "the library has caught up")
        try await expectShown(["B", "A"])
    }

    /// The same, when the library goes from before both edits straight to after them.
    func testAddingASecondCopyThenRemovingTheFirstSurvivesACatchUpInOneGo() async throws {
        try library("A", "B")
        try await add(songA)
        try await remove(songA, at: 0)
        try await expectShown(["B", "A"])

        try library("B", "A")

        try await expectShown(["B", "A"])
        try await expectShown(["B", "A"])
        // The record ended with that read: another copy added on another device afterwards shows
        // as it is.
        clock.now += AppleMusicPendingLibraryEdits.settledGrace + 1
        try library("B", "A", "A")
        try await expectShown(["B", "A", "A"], "a later change made elsewhere")
    }

    /// Sequence 2 of #393: I remove the only A, then add it back while the read still has the
    /// old copy. A read that has the removal but not the re-add still shows A.
    func testRemovingTheOnlyCopyThenAddingItBackKeepsShowingIt() async throws {
        try library("A", "B")
        try await remove(songA, at: 0)
        try await expectShown(["B"])

        try await add(songA)

        try await expectShown(["B", "A"], "a read from before both edits")
        try library("B")
        try await expectShown(["B", "A"], "a read with the removal only")
        try library("B", "A")
        try await expectShown(["B", "A"], "the library has caught up")
        // Past the moment reads that started before the catch-up can still finish.
        clock.now += AppleMusicPendingLibraryEdits.settledGrace + 1
        try library("B")
        try await expectShown(["B"], "the record ended once the library had both edits")
    }

    /// A song listed twice: I remove its first copy and add it back. The library going straight
    /// from before both edits to after them looks the same by count, but its copies sit
    /// elsewhere: the read after them is shown as it is, not moved around again.
    func testRemovingOneOfTwoCopiesThenAddingItBackSurvivesACatchUpInOneGo() async throws {
        try library("A", "A", "B")
        try await remove(songA, at: 0)
        try await add(songA)
        try await expectShown(["A", "B", "A"], "a read from before both edits")

        try library("A", "B", "A")

        try await expectShown(["A", "B", "A"], "the library has caught up")
        try await expectShown(["A", "B", "A"])
    }

    /// The same with an intermediate read in between, then the rest at once.
    func testRemovingOneOfTwoCopiesThenAddingItBackShowsEveryStep() async throws {
        try library("A", "A", "B")
        try await remove(songA, at: 0)
        try await add(songA)

        try library("A", "B")
        try await expectShown(["A", "B", "A"], "a read with the removal only")
        try library("A", "B", "A")
        try await expectShown(["A", "B", "A"], "the library has caught up")
        // Past the moment reads that started before the catch-up can still finish.
        clock.now += AppleMusicPendingLibraryEdits.settledGrace + 1
        try library("A", "B")
        try await expectShown(["A", "B"], "the record ended once the library had both edits")
    }

    /// Two songs each listed twice: removing the first A and adding it back, then the library
    /// catching up in one go, keeps the A that stayed in its place.
    func testRemovingOneOfTwoCopiesNextToAnotherRepeatedSongKeepsTheOtherCopyInPlace() async throws {
        try library("A", "A", "B", "B")
        try await remove(songA, at: 0)
        try await add(songA)
        try await expectShown(["A", "B", "B", "A"])
        try library("A", "B", "B", "A")
        try await expectShown(["A", "B", "B", "A"], "caught up without reading the removal")
        try await expectShown(["A", "B", "B", "A"], "repeat read")
    }

    /// Two songs each removed and added back: the library catching up in one go lists them in
    /// the order they were added back.
    func testTwoSongsRemovedAndAddedBackKeepTheOrderTheyWereAddedIn() async throws {
        lookup.songsByID[songB] = AppleMusicSongReference(
            itemID: songB, catalogID: "506650077",
            musicAppPersistentID: AppleMusicLibraryEditor.musicAppPersistentID(fromMusicKitID: songB),
            isInLibrary: true, title: "B", artistName: "Santigold"
        )
        lookup.catalogTracksByID["506650077"] = AppleMusicLibraryEditorTests.track(
            id: "506650077", name: "B", artist: "Santigold")
        try library("A", "B", "C")
        try await remove(songA, at: 0)
        try await add(songA)
        try await remove(songB, at: 1)
        try await add(songB)
        try await expectShown(["C", "A", "B"])
        try library("C", "A", "B")
        try await expectShown(["C", "A", "B"], "all four edits caught up without intermediate reads")
    }

    /// A removed and added back, then a second copy of B added: the read after all three is
    /// shown as it is.
    func testAnotherSongGainingACopyDoesNotMoveTheReAddedSong() async throws {
        lookup.songsByID[songB] = AppleMusicSongReference(
            itemID: songB, catalogID: "506650077",
            musicAppPersistentID: AppleMusicLibraryEditor.musicAppPersistentID(fromMusicKitID: songB),
            isInLibrary: true, title: "B", artistName: "Santigold"
        )
        lookup.catalogTracksByID["506650077"] = AppleMusicLibraryEditorTests.track(
            id: "506650077", name: "B", artist: "Santigold")
        try library("A", "B")
        try await remove(songA, at: 0)
        try await add(songA)
        try await add(songB)
        try await expectShown(["B", "A", "B"])
        try library("B", "A", "B")
        try await expectShown(["B", "A", "B"], "all three caught up")
    }

    /// Reordering moments after a read showed every edit: the next read shows the new order,
    /// not the order the edits were made in.
    func testReorderingRightAfterTheLibraryCaughtUpShowsTheNewOrder() async throws {
        try library("A", "B")
        try await add(songA)
        try library("A", "B", "A")
        try await expectShown(["A", "B", "A"], "the library has the addition")

        _ = try await provider.reorderPlaylistTracks(
            playlistID: playlistID,
            reorder: MusicPlaylistReorder(order: [2, 0, 1], currentTrackIDs: [songA, songB, songA]),
            snapshotID: nil
        )
        try library("A", "A", "B")

        try await expectShown(["A", "A", "B"])
    }

    /// The follow-up on #393: an uploaded song (a library `i.` ID with no catalog ID) added to a
    /// playlist shows there at once, from the library song's own details.
    func testAnUploadedSongShowsInThePlaylistAtOnce() async throws {
        // An uploaded file is a library song with no catalog release to name.
        let uploaded = try AppleMusicFixtures.song(
            id: "i.uploadedDemo", title: "Demo Take", artist: "Me", persistentID: "4221837312334433019")
        var reference = MusicKitLibraryLookup.reference(
            uploaded, identity: AppleMusicSongIdentity(encoding: uploaded), itemID: "i.uploadedDemo", isInLibrary: true)
        reference.catalogID = nil
        reference.cloudLibraryID = "i.uploadedDemo"
        lookup.songsByID["i.uploadedDemo"] = reference
        try library("B")

        try await add("i.uploadedDemo")

        try await expectShown(["B", "Demo Take"])
    }

    // MARK: - Adds through the API, removals through the Music app

    private func knowSongB() {
        lookup.songsByID[songB] = AppleMusicSongReference(
            itemID: songB, catalogID: "506650077",
            musicAppPersistentID: AppleMusicLibraryEditor.musicAppPersistentID(fromMusicKitID: songB),
            isInLibrary: true, title: "B", artistName: "Santigold"
        )
        lookup.catalogTracksByID["506650077"] = AppleMusicLibraryEditorTests.track(
            id: "506650077", name: "B", artist: "Santigold")
    }

    /// The add goes through the API (slow), the removal through the Music app (local): a read can
    /// have the later removal before the earlier add.
    func testAnAddStaysWhenALaterRemovalOfAnotherSongReachesTheLibraryFirst() async throws {
        knowSongB()
        try library("A", "B")
        try await add(songA)
        try await remove(songB, at: 1)
        try await expectShown(["A", "A"], "a read from before both edits")

        try library("A")

        try await expectShown(["A", "A"], "the Music app removal is in, the API add is not yet")
    }

    /// Sequence 1 of #393 with the library catching up in the order the routes are fast.
    func testSequenceOneWhenTheRemovalReachesTheLibraryBeforeTheAdd() async throws {
        try library("A", "B")
        try await add(songA)
        try await remove(songA, at: 0)

        try library("B")

        try await expectShown(["B", "A"], "the Music app removal is in, the API add is not yet")
    }

    /// Removing a copy added through the API that no read lists yet is refused: the Music app's
    /// playlist doesn't have it, so its script would take the listed copy out instead.
    func testRemovingACopyStillOnItsWayFromTheCloudIsRefused() async throws {
        try library("A", "B")
        try await add(songA)

        do {
            try await remove("506650076", at: 2)
            XCTFail("the removal went through")
        } catch {
            XCTAssertEqual(error as? AppleMusicLibraryEditError, .notInMusicYet)
        }

        try await expectShown(["A", "B", "A"], "nothing changed")
    }

    // MARK: - Review of #553

    private let songC = "-3017376107758730010"

    /// C is a library row the API has no ID for, so adding it goes through the Music app.
    private func knowSongCOnlyByItsPersistentID() {
        var reference = AppleMusicSongReference(
            itemID: songC,
            musicAppPersistentID: AppleMusicLibraryEditor.musicAppPersistentID(fromMusicKitID: songC),
            isInLibrary: true, title: "C", artistName: "Santigold"
        )
        reference.shownTrack = AppleMusicLibraryEditorTests.track(id: songC, name: "C", artist: "Santigold")
        lookup.songsByID[songC] = reference
    }

    /// I add A (through the API, slow), then C (through the Music app, at once). A read that has
    /// C but not A yet shows the copies in the order I added them.
    func testAnAPIAddThenAMusicAppAddShowBoth() async throws {
        knowSongCOnlyByItsPersistentID()
        try library("B")
        try await add(songA)
        try await add(songC)
        try await expectShown(["B", "A", "C"])

        try library("B", "C")

        try await expectShown(
            ["B", "C", "A"], "the Music app's add is in, the API's is on its way after the rows the read has")
    }

    /// The same, and I remove C where it is shown: the Music app has C, so it goes through.
    func testRemovingTheMusicAppsAddWhileTheAPIAddIsOnItsWayWorks() async throws {
        knowSongCOnlyByItsPersistentID()
        try library("B")
        try await add(songA)
        try await add(songC)
        try library("B", "C")
        let names = try await shown()
        let position = try XCTUnwrap(names.firstIndex(of: "C"))

        do {
            try await remove(songC, at: position)
        } catch {
            XCTFail("removing C at \(position) of \(names) was refused: \(error)")
        }
    }

    /// The same, and I remove A where it is shown: the Music app doesn't have it yet, so it's refused.
    func testRemovingTheAPIAddWhileTheMusicAppAddIsInIsRefused() async throws {
        knowSongCOnlyByItsPersistentID()
        try library("B")
        try await add(songA)
        try await add(songC)
        try library("B", "C")
        let names = try await shown()
        let position = try XCTUnwrap(names.firstIndex(of: "A"))

        do {
            try await remove("506650076", at: position)
            XCTFail("removing A at \(position) of \(names) went through: the Music app would take another row")
        } catch {
            XCTAssertEqual(error as? AppleMusicLibraryEditError, .notInMusicYet)
        }
    }

    /// I add A through the API; C is added on another device and the library lists it first.
    /// Then I remove B: my add of A is still on its way and must keep showing.
    func testAnEditAfterASongAddedElsewhereKeepsAPendingAdd() async throws {
        knowSongB()
        try library("B")
        try await add(songA)
        try library("B", "C")
        try await expectShown(["B", "C", "A"])

        try await remove(songB, at: 0)

        try library("C")
        try await expectShown(["C", "A"], "the removal is in, my add of A is not yet")
    }

    /// I add A; once it reached the cloud it is moved to the top on another device, and the
    /// library on this Mac lists it there. A shows once, not twice for twelve hours.
    func testAnAddMovedElsewhereShowsOnce() async throws {
        try library("B")
        try await add(songA)
        try await expectShown(["B", "A"])

        try library("A", "B")

        try await expectShown(["A", "B"], "the library lists my add, moved to the top")
        try await expectShown(["A", "B"], "the next read")
    }

    /// Once a read lists the added copy, the Music app has it and removing it works.
    func testRemovingTheCopyJustAddedWorksOnceTheLibraryListsIt() async throws {
        try library("A", "B")
        try await add(songA)
        try library("A", "B", "A")
        try await expectShown(["A", "B", "A"], "the library has the addition")

        try await remove(songA, at: 2)

        try await expectShown(["A", "B"], "a read from before the removal")
        try library("A", "B")
        try await expectShown(["A", "B"])
    }

    // MARK: - Second review of #553

    /// Rows by name, any song: A, B and C as `library` names them, others under their own IDs.
    private func libraryRows(_ names: [String]) throws {
        let ids = ["A": songA, "B": songB, "C": songC]
        source.tracksByPlaylistID[playlistID] = try names.enumerated().map { _, name in
            let id = ids[name] ?? "-30173761077587300\(Int(name.unicodeScalars.first!.value))"
            return .song(
                try AppleMusicFixtures.song(
                    id: id, title: name, artist: "Santigold", catalogID: "5066\(Int(name.unicodeScalars.first!.value))")
            )
        }
    }

    /// In [C, B] I add A through the API (on its way), then C through the Music app (in at once).
    /// The view is [C, B, A, C] while the Music app's playlist is [C, B, C]. Removing the C I just
    /// added must take that copy: the Music app's script reads the position I picked in its own
    /// playlist, and falls back to the song's first copy when the position isn't the song.
    func testRemovingAMusicAppAddShownAfterAnAPIAddTakesThatCopyInMusic() async throws {
        knowSongCOnlyByItsPersistentID()
        try library("C", "B")
        try await add(songA)
        try await add(songC)
        try library("C", "B", "C")
        let names = try await shown()
        XCTAssertEqual(names, ["C", "B", "C", "A"])

        try await remove(songC, at: 2)

        // The Music app's playlist is [C, B, C]: the copy I picked is its row 2.
        let call = try XCTUnwrap(musicApp.calls.last)
        XCTAssertTrue(
            call.hasSuffix("@[2]])"),
            "the Music app was told \(call); on its [C, B, C] that takes the first C, not the one I picked")
    }

    /// [A, B] with my add of a second B on its way. I unlike A (Music takes it out of every
    /// playlist), then add A back to this playlist. The playlist is [B, B, A].
    func testASongUnlikedThenAddedBackToAPlaylistWithPendingEditsShowsOnce() async throws {
        knowSongB()
        try library("A", "B")
        try await add(songB)
        try await expectShown(["A", "B", "B"])
        try await provider.removeSavedAlbums(ids: [lookup.albumHolding([songA])])
        try await expectShown(["B", "B"], "A left the playlist with the library")

        try await add(songA)

        try await expectShown(["B", "B", "A"], "a read from before the unlike")
        try library("B", "B", "A")
        try await expectShown(["B", "B", "A"], "the library has caught up")
    }

    /// In [A, B] I add C through the Music app, remove A, then (after a song E was added on another
    /// device) remove B. The Music app makes these in order, so a read can have the add of C only.
    func testMusicAppEditsKeepTheirOrderWhenTheRecordMovesOntoARead() async throws {
        knowSongB()
        knowSongCOnlyByItsPersistentID()
        try library("A", "B")
        try await add(songC)
        try await remove(songA, at: 0)
        try libraryRows(["A", "B", "E"])
        try await expectShown(["B", "E", "C"], "E from elsewhere, none of my edits in yet")

        try await remove(songB, at: 0)

        try libraryRows(["A", "B", "E", "C"])
        try await expectShown(["E", "C"], "the Music app's add of C is in, its removals are not yet")
    }

    // MARK: - Third review of #553

    /// [A, B, C] with my add of A on its way. On another device C is moved to the top, and the
    /// library lists that. The playlist is [C, A, B] with my A after it, as `main` showed it.
    func testARowMovedElsewhereShowsWhereTheReadHasIt() async throws {
        try library("A", "B", "C")
        try await add(songA)
        try await expectShown(["A", "B", "C", "A"])

        try library("C", "A", "B")

        try await expectShown(["C", "A", "B", "A"], "C was moved to the top on another device")
    }

    /// [A, B, A] with my add of B on its way. On another device the first A is removed. The
    /// playlist is [B, A] with my B after it.
    func testTheFirstCopyRemovedElsewhereKeepsTheOrderOfTheRead() async throws {
        knowSongB()
        try library("A", "B", "A")
        try await add(songB)
        try await expectShown(["A", "B", "A", "B"])

        try library("B", "A")

        try await expectShown(["B", "A", "B"], "the first A was removed on another device")
    }

    /// In [C, B] I add A through the API, then C through the Music app: I see [C, B, A, C]. The
    /// library then lists my API add after the Music app's: [C, B, C, A]. Without reloading, I
    /// remove the C I added (position 3 of what I see). The view hides the library's row 2 (the
    /// last C), so the Music app must be told its row 2 too, not the first C.
    func testARemovalFromAnOlderViewTellsTheMusicAppTheRowItHides() async throws {
        knowSongCOnlyByItsPersistentID()
        try library("C", "B")
        try await add(songA)
        try await add(songC)
        try library("C", "B", "C")
        try await expectShown(["C", "B", "C", "A"])
        try library("C", "B", "C", "A")

        try await remove(songC, at: 2)

        let call = try XCTUnwrap(musicApp.calls.last)
        XCTAssertTrue(
            call.hasSuffix("@[2]])"),
            "the Music app was told \(call): on its [C, B, C, A] the copy I picked is row 2"
        )
    }

    // MARK: - #570

    /// Starts a read of the playlist that reads its rows now and finishes only when the returned
    /// gate opens.
    private func heldRead() async -> (read: Task<[MusicTrack], Error>, release: LibraryEditsGate) {
        let gate = LibraryEditsGate()
        let started = LibraryEditsGate()
        source.playlistTracksGate = gate
        source.onPlaylistTracks = { started.open() }
        let provider = provider!
        let playlistID = playlistID
        let read = Task {
            try await provider.playlistTracks(playlistID: playlistID, limit: 100, maxPages: 1).compactMap {
                item -> MusicTrack? in
                guard case .track(let track) = item.content else { return nil }
                return track
            }
        }
        await started.wait()
        source.playlistTracksGate = nil
        source.onPlaylistTracks = nil
        return (read, gate)
    }

    /// A 10,001-row playlist starts with C; every other row is B. I add C through the Music app,
    /// which appends it at row 10,001. A read stops at 10,000 rows, so Spotiglass can't know where
    /// that row is: removing the C I added is refused, and the Music app is told nothing (it would
    /// fall back to the C at the top).
    func testRemovingAMusicAppAddAfterAReadCutAtItsLimitIsRefused() async throws {
        knowSongCOnlyByItsPersistentID()
        let c = AppleMusicLibraryEditorTests.track(id: songC, name: "C", artist: "Santigold")
        let b = AppleMusicLibraryEditorTests.track(id: songB, name: "B", artist: "Santigold")
        let listed = [c] + Array(repeating: b, count: 9_999)
        let row = { (track: MusicTrack) in
            (track: track, keys: Set([track.id, AppleMusicPendingLibraryEdits.metadataKey(track)]))
        }
        pending.recordPlaylistAdditions(
            [(c, try XCTUnwrap(lookup.songsByID[songC]))], route: .musicApp, playlistID: playlistID, shown: listed
        )
        // The read before the removal stops at its limit, before the row Music added.
        let shown = pending.applied(toPlaylistTracks: listed.map(row), playlistID: playlistID, isComplete: false)
        XCTAssertEqual(shown.count, 10_001)

        do {
            try await editor.removeFromPlaylist(
                playlistID: playlistID, removals: [(songID: songC, positions: [10_000])], shownTracks: shown)
            XCTFail("the removal went through")
        } catch {
            XCTAssertEqual(error as? AppleMusicLibraryEditError, .notInMusicYet)
        }
        XCTAssertEqual(musicApp.calls, [], "the Music app is told nothing")
    }

    /// The same 10,001-row playlist, opened again: the browser first shows the rows counting
    /// read, which stops at 10,000 too. Removing the C I added through the Music app from that
    /// list is refused as well.
    func testRemovingAMusicAppAddFromTheCountedRowsOfALongPlaylistIsRefused() async throws {
        knowSongCOnlyByItsPersistentID()
        let c = try AppleMusicFixtures.song(id: songC, title: "C", artist: "Santigold", catalogID: "506650078")
        let b = try AppleMusicFixtures.song(id: songB, title: "B", artist: "Santigold", catalogID: "506650077")
        source.tracksByPlaylistID[playlistID] = [.song(c)] + Array(repeating: .song(b), count: 9_999)
        _ = await provider.playlistTrackCounts(playlistIDs: [playlistID])
        let counted = await provider.lastReadPlaylistTracks(playlistID: playlistID) ?? []
        let listed = counted.compactMap { item -> MusicTrack? in
            guard case .track(let track) = item.content else { return nil }
            return track
        }
        XCTAssertEqual(listed.count, 10_000)
        pending.recordPlaylistAdditions(
            [
                (
                    AppleMusicLibraryEditorTests.track(id: songC, name: "C", artist: "Santigold"),
                    try XCTUnwrap(lookup.songsByID[songC])
                )
            ],
            route: .musicApp, playlistID: playlistID, shown: listed
        )
        let shown = (await provider.lastReadPlaylistTracks(playlistID: playlistID) ?? []).compactMap {
            item -> MusicTrack? in
            guard case .track(let track) = item.content else { return nil }
            return track
        }
        XCTAssertEqual(shown.count, 10_001)

        do {
            try await editor.removeFromPlaylist(
                playlistID: playlistID, removals: [(songID: songC, positions: [10_000])], shownTracks: shown)
            XCTFail("the removal went through")
        } catch {
            XCTAssertEqual(error as? AppleMusicLibraryEditError, .notInMusicYet)
        }
        XCTAssertEqual(musicApp.calls, [], "the Music app is told nothing")
    }

    /// [B]: I add A through the API (on its way). A read of [B] starts and finishes late.
    /// Meanwhile I add C through the Music app, the library reads [B, C], E is added on another
    /// device and a read shows [B, C, E, A]. I remove B, which moves the record onto that read.
    /// The late read of [B] has neither of my adds: it shows [C, A].
    func testALateReadAfterTheRecordMovedOntoANewerOneKeepsMyAdds() async throws {
        knowSongB()
        knowSongCOnlyByItsPersistentID()
        try library("B")
        try await add(songA)
        let late = await heldRead()
        try await add(songC)
        try library("B", "C")
        try await expectShown(["B", "C", "A"])
        try libraryRows(["B", "C", "E", "A"])
        try await expectShown(["B", "C", "E", "A"])

        try await remove(songB, at: 0)
        late.release.open()

        let shown = try await late.read.value.map(\.name)
        XCTAssertEqual(shown, ["C", "A"], "my adds of C and A, which the late read doesn't have yet")
        try await expectShown(["C", "E", "A"], "a fresh read")
    }

    /// The same sequence: the late read shows [C, A], with C as a copy it doesn't list yet. A
    /// newer read placed C among the rows, and this older read only counts from its own rows, so
    /// it would guess where the Music app has it (here the guess happens to be right). Removing
    /// that C from what the late read showed is refused, and the Music app is told nothing.
    func testRemovingACopyANewerReadPlacedFromAnOlderViewIsRefused() async throws {
        knowSongB()
        knowSongCOnlyByItsPersistentID()
        try library("B")
        try await add(songA)
        let late = await heldRead()
        try await add(songC)
        try library("B", "C")
        try await expectShown(["B", "C", "A"])
        try libraryRows(["B", "C", "E", "A"])
        try await expectShown(["B", "C", "E", "A"])
        try await remove(songB, at: 0)
        late.release.open()
        let shown = try await late.read.value
        XCTAssertEqual(shown.map(\.name), ["C", "A"])
        let calls = musicApp.calls

        do {
            try await editor.removeFromPlaylist(
                playlistID: playlistID, removals: [(songID: songC, positions: [0])], shownTracks: shown)
            XCTFail("the removal went through")
        } catch {
            XCTAssertEqual(error as? AppleMusicLibraryEditError, .notInMusicYet)
        }
        XCTAssertEqual(musicApp.calls, calls, "the Music app is told nothing")
    }

    /// [A, B]: a read of [A, B] starts and finishes late. I remove A; E is added on another
    /// device and a read shows [B, E]. I remove B, which moves the record onto that read. The
    /// late read still lists A and B, both of which I removed: it shows neither.
    func testALateReadAfterTheRecordMovedOntoANewerOneKeepsMyRemovals() async throws {
        knowSongB()
        try library("A", "B")
        let late = await heldRead()
        try await remove(songA, at: 0)
        try libraryRows(["B", "E"])
        try await expectShown(["B", "E"])

        try await remove(songB, at: 0)
        late.release.open()

        let shown = try await late.read.value.map(\.name)
        XCTAssertEqual(shown, [], "the late read has both songs I removed")
        try await expectShown(["E"], "a fresh read")
    }

    /// [A, B, C]: I remove A and B in one go. The Music app deletes them one at a time, so a read
    /// in between lists [A, C]. A newer read [C] finishes first; then the one from in between
    /// finishes. A doesn't come back.
    func testALateReadFromPartwayThroughAMultiRowRemovalKeepsTheRemovedSongOut() async throws {
        knowSongB()
        try library("A", "B", "C")
        try await provider.removeTracksFromPlaylist(
            playlistID: playlistID,
            items: [
                MusicPlaylistTrackRemoval(uri: "applemusic:song:\(songA)", positions: [0]),
                MusicPlaylistTrackRemoval(uri: "applemusic:song:\(songB)", positions: [1]),
            ],
            snapshotID: nil
        )
        try library("A", "C")
        let between = await heldRead()
        try library("C")
        try await expectShown(["C"], "the newer read")

        between.release.open()

        let shown = try await between.read.value.map(\.name)
        XCTAssertEqual(shown, ["C"], "the read from partway through the removal")
    }

    // MARK: - #569

    /// [A, B] with nothing pending. I unlike A (Music takes it out of every playlist), then add A
    /// back to this playlist through the API. Every read until the library has both shows A once,
    /// at the end.
    func testASongUnlikedThenAddedBackToAPlaylistWithNothingPendingShowsOnceAtTheEnd() async throws {
        try library("A", "B")
        try await expectShown(["A", "B"])
        try await provider.removeSavedAlbums(ids: [lookup.albumHolding([songA])])
        try await expectShown(["B"], "A left the playlist with the library")

        try await add(songA)

        try library("A", "B")
        try await expectShown(["B", "A"], "a read from before both edits")
        try library("B")
        try await expectShown(["B", "A"], "a read with the unlike but not the add")
        try library("B", "A")
        try await expectShown(["B", "A"], "the library has caught up")
        try await expectShown(["B", "A"])
    }

    /// The same when this Mac's library already left A out by the time I add it back: a read
    /// that started before the unlike and ends after the add still shows A once, at the end.
    func testASongUnlikedThenAddedBackAfterTheLibraryLeftItOutShowsOnceAtTheEnd() async throws {
        try library("A", "B")
        try await expectShown(["A", "B"])
        try await provider.removeSavedAlbums(ids: [lookup.albumHolding([songA])])
        try library("B")
        try await expectShown(["B"], "the library has the unlike")

        try await add(songA)

        try library("A", "B")
        try await expectShown(["B", "A"], "a read from before both edits")
        try library("B")
        try await expectShown(["B", "A"], "a read with the unlike but not the add")
        try library("B", "A")
        try await expectShown(["B", "A"], "the library has caught up")
    }

    /// The same with A in the playlist twice: Music takes both copies out, and A shows once.
    func testASongListedTwiceUnlikedThenAddedBackShowsOnceAtTheEnd() async throws {
        try library("A", "B", "A")
        try await provider.removeSavedAlbums(ids: [lookup.albumHolding([songA])])
        try await expectShown(["B"], "both copies left the playlist with the library")

        try await add(songA)

        try library("A", "B", "A")
        try await expectShown(["B", "A"], "a read from before both edits")
        try library("B")
        try await expectShown(["B", "A"], "a read with the unlike but not the add")
        try library("B", "A")
        try await expectShown(["B", "A"], "the library has caught up")
    }

    /// [A, B] with nothing pending. I unlike A, then E arrives from another device before I add A
    /// back through the API (#821). Every read until the library has both edits shows A once, at
    /// the end.
    func testASongUnlikedThenARowFromElsewhereThenAddedBackShowsOnceAtTheEnd() async throws {
        try libraryRows(["A", "B"])
        try await expectShown(["A", "B"])
        try await provider.removeSavedAlbums(ids: [lookup.albumHolding([songA])])
        try await expectShown(["B"], "A left the playlist with the library")
        try libraryRows(["B", "E"])
        try await expectShown(["B", "E"], "E from elsewhere")

        try await add(songA)
        try await expectShown(["B", "E", "A"], "right after the add")

        try libraryRows(["A", "B"])
        try await expectShown(["B", "A"], "a read from before the unlike and before E")
        try libraryRows(["A", "B", "E"])
        try await expectShown(["B", "E", "A"], "a read from before the unlike, with E")
        try libraryRows(["B"])
        try await expectShown(["B", "A"], "a read with the unlike, before E")
        try libraryRows(["B", "E"])
        try await expectShown(["B", "E", "A"], "a read with the unlike and E but not the add")
        try libraryRows(["B", "E", "A"])
        try await expectShown(["B", "E", "A"], "the library has caught up")
        try await expectShown(["B", "E", "A"])
    }

    /// [A, A, B]. I remove the first A. A read that stops early with [A, B] is the playlist after
    /// the removal: it keeps the A that's still there (#821).
    func testARemovedDuplicateDoesNotHideTheCopyLeftInAReadThatStopsEarly() async throws {
        try libraryRows(["A", "A", "B"])
        try await expectShown(["A", "A", "B"])
        let tracks = try await provider.playlistTracks(playlistID: playlistID, limit: 100, maxPages: 1)
            .compactMap { item -> MusicTrack? in
                guard case .track(let track) = item.content else { return nil }
                return track
            }
        try await remove(songA, at: 0)
        try await expectShown(["A", "B"], "right after the removal")

        let read = [tracks[1], tracks[2]].map {
            (track: $0, keys: Set([$0.id, AppleMusicPendingLibraryEdits.metadataKey($0)]))
        }
        let shown = pending.applied(toPlaylistTracks: read, playlistID: playlistID, isComplete: false)
        XCTAssertEqual(shown.map(\.name), ["A", "B"])
    }

    /// [A, B]. I add C through the Music app, E arrives from another device, I remove C, F arrives
    /// from another device, I remove B. Every read with the rows from elsewhere shows [A, E, F].
    func testMusicAppEditsMixedWithRowsFromElsewhereKeepEveryRemoval() async throws {
        knowSongB()
        knowSongCOnlyByItsPersistentID()
        try library("A", "B")
        try await add(songC)
        try libraryRows(["A", "B", "E"])
        try await expectShown(["A", "B", "E", "C"], "E from elsewhere, my add of C not in yet")
        try await remove(songC, at: 3)
        try libraryRows(["A", "B", "E", "F"])
        try await expectShown(["A", "B", "E", "F"], "F from elsewhere")
        try await remove(songB, at: 1)

        try libraryRows(["A", "B", "E", "F"])
        try await expectShown(["A", "E", "F"], "a read with none of my edits")
        try libraryRows(["A", "B", "C", "E", "F"])
        try await expectShown(["A", "E", "F"], "a read with my add of C but not its two removals")
        try libraryRows(["A", "B", "E", "F"])
        try await expectShown(["A", "E", "F"], "a read with the add and the removal of C")
        try libraryRows(["A", "E", "F"])
        try await expectShown(["A", "E", "F"], "the library has caught up")
    }

}

/// Holds the first `size` requests until all of them are out, and counts how many run at once.
private actor RequestMeeting {
    private let size: Int
    private var held: [CheckedContinuation<Void, Never>] = []
    private var running = 0
    private(set) var arrived = 0
    private(set) var mostAtOnce = 0

    init(size: Int) {
        self.size = size
    }

    func arrive() async {
        arrived += 1
        running += 1
        mostAtOnce = max(mostAtOnce, running)
        if arrived < size {
            await withCheckedContinuation { held.append($0) }
        } else {
            for request in held { request.resume() }
            held = []
        }
    }

    func leave() {
        running -= 1
    }
}
