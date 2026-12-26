import XCTest

@testable import Spotiglass

/// The prepared search has to find, rank and order exactly what scoring every row did.
@MainActor
final class PaletteSearchTextTests: XCTestCase {
    override func tearDown() {
        SpotiglassL10n.settingsStore = nil
        super.tearDown()
    }

    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state ^ (state >> 29)
        }
    }

    private static let titles = [
        "Love", "Glove", "love song", "Self-Love", "Love (Remastered 2011)", "L O V E", "lo ve", " Love ", "",
        "Straße", "STRASSE", "Größe", "ẞ", "İstanbul", "Istanbul", "ISPARTA", "ısı", "istanbul",
        "Café del Mar", "Cafe\u{301} del Mar", "Cafe del Mar", "Beyoncé", "Beyonce\u{301}", "Ange\u{301}lique",
        "Ａｃｅ", "\u{212B}ngström", "Ångström", "A\u{30A}ngstro\u{308}m", "\u{212A}elvin", "Kelvin",
        "夜に駆ける", "が", "か\u{3099}", "한국", "\u{1112}\u{1161}\u{11AB}국", "恋 love 恋", "恋love恋",
        "👨‍👩‍👧 Family", "👨", "🇨🇭 Swiss", "🇨🇭🇩🇪", "❤️ Love", "Love❤️", "1\u{FE0F}\u{20E3} One",
        "Don't Stop", "Don’t Stop", "AC/DC", "What; Now", "What\u{37E} Now", "50% Off", "½ Love", "x\u{301}love",
        "love\u{301}", "love\r\nsong", "line\nlove", "tab\tlove", "\u{600}love", "\u{D4E}(love", "zero\u{200D}width",
        "Σίσυφος", "ΣΊΣΥΦΟΣ", "क\u{93C}", "\u{958}", "Q\u{323}\u{307}", "Q\u{307}\u{323}", "a \u{301}b",
    ]

    private static let queries = [
        "lo", "love", "LOVE", " love ", "l o", "ve", "ove", "e s", "(rem", "2011", "-love", "love (", "v e",
        "ß", "ss", "straße", "STRASSE", "ẞ", "i", "İ", "ı", "I", "ist", "İst", "i\u{307}", "é", "e\u{301}", "\u{301}",
        "café", "cafe\u{301}", "cafe", "beyoncé", "å", "\u{212B}", "a\u{30A}", "k", "\u{212A}", "が", "か", "か\u{3099}",
        "한", "\u{1112}\u{1161}\u{11AB}", "\u{1112}", "夜に", "に駆", "恋", "恋l", "👨", "👨‍👩‍👧", "🇨🇭", "🇩🇪", "🇭🇩", "❤️", "❤", "1",
        "1\u{FE0F}\u{20E3}",
        "don't", "don’t", "ac/dc", "acdc", ";", "\u{37E}", "%", "½", "\r\n", "love\r\n", "\n", "\t", "", "  ",
        "\u{200D}",
        "σ", "ς", "ΣΊ", "क\u{93C}", "\u{958}", "q\u{323}", "q\u{307}\u{323}", "a b", "ab", "nothing here",
    ]

    /// The rows `score(for:)` finds, which is what the palette listed before.
    private func scored(_ rows: [(names: [String], subtitle: String?)], _ query: String) -> [PaletteSearchText.Hit] {
        rows.enumerated().compactMap { index, row in
            let item = CommandPaletteItem(
                id: "\(index)", title: row.names[0], subtitle: row.subtitle, iconSystemName: "",
                section: .thisPlaylist, keywords: Array(row.names.dropFirst()), action: {})
            let score = item.score(for: query)
            return score < 100 ? .init(row: index, score: score) : nil
        }
    }

    private func text(_ rows: [(names: [String], subtitle: String?)]) -> PaletteSearchText {
        var text = PaletteSearchText()
        for (index, row) in rows.enumerated() { text.append(row: index, names: row.names, subtitle: row.subtitle) }
        return text
    }

    func testFindsAndRanksWhatScoringEveryRowDoes() {
        let titles = Self.titles
        let rows = titles.indices.flatMap { index -> [(names: [String], subtitle: String?)] in
            [
                (names: [titles[index]], subtitle: String?.none),
                (names: [titles[index], titles[(index * 7 + 3) % titles.count]], subtitle: ""),
                (names: ["Other"], subtitle: titles[index]),
            ]
        }
        let prepared = text(rows)
        var found = 0
        for query in Self.queries where !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let expected = scored(rows, query)
            found += expected.count
            XCTAssertEqual(prepared.hits(for: query), expected, "\(query.debugDescription)")
        }
        XCTAssertGreaterThan(found, 1_000, "The queries hardly match anything, so this proves little")
    }

    func testRandomTextsRankTheSame() {
        var random = Seeded(state: 1417)
        let whole = (Self.titles + Self.queries).flatMap { $0.map(String.init) }
        let scalars = (Self.titles + Self.queries).flatMap { $0.unicodeScalars.map { String($0) } }
        let latin = ["lo", "ve", "a", "B", " ", " ", "-", "1", "é", "\u{301}", "\u{D4E}", "恋"]
        for round in 0..<3_000 {
            let pool = [whole, scalars, latin][round % 3]
            func made(_ length: ClosedRange<Int>) -> String {
                (0..<Int.random(in: length, using: &random)).map { _ in pool.randomElement(using: &random)! }.joined()
            }
            let rows = (0..<6).map { _ -> (names: [String], subtitle: String?) in
                (names: [made(0...7), made(0...5)], subtitle: Bool.random(using: &random) ? made(0...5) : nil)
            }
            let query = made(1...3)
            guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            XCTAssertEqual(text(rows).hits(for: query), scored(rows, query), "\(query.debugDescription) in \(rows)")
        }
    }

    // MARK: - The open page's songs

    private func songs(_ names: [String], artists: [String] = ["Artist", "Lovely Band"]) -> [TrackRowViewModel] {
        TrackRowViewModel.numberedTopTracks(
            names.enumerated().map { index, name in
                MusicTrack(
                    id: "s\(index)", name: name, artists: artists,
                    artistRefs: artists.map { MusicArtistRef(id: $0, name: $0) }, albumArtworkURL: nil,
                    durationMilliseconds: 1, isExplicit: false, isPlayable: index % 11 != 10, linkedFromID: nil,
                    uri: "spotify:track:s\(index)")
            })
    }

    private func environment(isPinned: @escaping (String) -> Bool = { _ in false })
        -> PlaylistBrowserPaletteSearchEnvironment
    {
        PlaylistBrowserPaletteSearchEnvironment(
            isPinnedByID: isPinned, pin: { _ in }, unpin: { _ in }, playURI: { _ in }, openPlaylist: { _ in },
            openArtist: { _, _ in }, openAlbum: { _, _, _, _ in }, addToQueue: { _ in })
    }

    func testSongsAreListedInTheSameOrderAsBefore() {
        // Every title three times: the same score and title keep the playlist's order.
        let rows = songs(Self.titles + Self.titles.reversed() + Self.titles)
        let index = PaletteSearchIndex()
        for query in Self.queries {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            var expected: [(row: TrackRowViewModel, score: Int)] = []
            for row in rows where row.playableURI != nil && !trimmed.isEmpty {
                let item = CommandPaletteItem(
                    id: row.id, title: row.title, subtitle: row.subtitle, iconSystemName: "", section: .thisPlaylist,
                    keywords: [row.subtitle] + row.artistRefs.map(\.name), action: {})
                let score = item.score(for: trimmed)
                if score < 100 { expected.append((row, score)) }
            }
            expected.sort { $0.score != $1.score ? $0.score < $1.score : $0.row.title < $1.row.title }
            let matches = PlaylistBrowserPaletteSearchBuilder.inPlaylistMatches(
                from: rows, trimmedQuery: trimmed, environment: environment(), index: index)
            XCTAssertEqual(
                matches.items().map(\.id), expected.map { "track-\($0.row.id)" }, "\(query.debugDescription)")
            XCTAssertEqual(matches.items(limit: 6).map(\.id), expected.prefix(6).map { "track-\($0.row.id)" })
        }
    }

    func testLibraryPlaylistsAreListedInTheSameOrderAsBefore() {
        let lists = (Self.titles + Self.titles).enumerated().map { index, name in
            PlaylistRowViewModel(PlaylistBrowsingTestFixtures.playlist(id: "p\(index)", name: name))
        }
        let index = PaletteSearchIndex()
        for query in Self.queries + ["owner", "tracks", "p1"] {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            var expected: [(row: PlaylistRowViewModel, score: Int)] = []
            for row in lists {
                let item = CommandPaletteItem(
                    id: row.id, title: row.title, subtitle: row.ownerTracksLine(currentUserID: "me"),
                    iconSystemName: "", section: .myPlaylists, keywords: [row.localizedOwner(), row.title, row.id],
                    action: {})
                let score = item.score(for: trimmed)
                if score < 100 { expected.append((row, score)) }
            }
            expected.sort { $0.score != $1.score ? $0.score < $1.score : $0.row.title < $1.row.title }
            let found = PlaylistBrowserPaletteSearchBuilder.localLibraryPlaylistMatches(
                visiblePlaylists: lists, trimmedQuery: trimmed, environment: environment(), index: index,
                currentUserID: "me")
            XCTAssertEqual(found.map(\.id), expected.map { "playlist-\($0.row.id)" }, "\(query.debugDescription)")
        }
    }

    func testOnlyShownRowsAreBuilt() {
        var lookups = 0
        let rows = songs((0..<500).map { "Love \($0)" })
        let matches = PlaylistBrowserPaletteSearchBuilder.inPlaylistMatches(
            from: rows, trimmedQuery: "love",
            environment: environment(isPinned: { _ in
                lookups += 1
                return false
            }))
        XCTAssertEqual(matches.count, rows.filter { $0.playableURI != nil }.count)
        XCTAssertEqual(lookups, 0)
        XCTAssertEqual(matches.items(limit: 6).count, 6)
        XCTAssertEqual(lookups, 6)
    }

    // MARK: - Keeping it in step with the page

    private func titles(_ query: String, in rows: [TrackRowViewModel], _ index: PaletteSearchIndex) -> [String] {
        PlaylistBrowserPaletteSearchBuilder.inPlaylistMatches(
            from: rows, trimmedQuery: query, environment: environment(), index: index
        ).items().map(\.title)
    }

    func testAnEditedListIsSearchedAsItIsNow() {
        let index = PaletteSearchIndex()
        var rows = songs(["Alpha", "Beta", "Alpine"])
        XCTAssertEqual(titles("al", in: rows, index), ["Alpha", "Alpine"])
        rows.remove(at: 0)
        XCTAssertEqual(titles("al", in: rows, index), ["Alpine"])
        rows[0] = songs(["Almost"])[0]
        XCTAssertEqual(titles("al", in: rows, index), ["Almost", "Alpine"])
        rows += songs(["Also"])
        XCTAssertEqual(titles("al", in: rows, index), ["Almost", "Alpine", "Also"])
    }

    func testALanguageSwitchIsSearchedInTheNewLanguage() throws {
        let store = try ViewTestHost.makeSettingsStore()
        SpotiglassL10n.settingsStore = store
        try store.mutate { $0.appearance.language = .english }
        // A song the service sent without a name shows a stand-in in the app's language.
        let rows = songs([""], artists: [])
        let index = PaletteSearchIndex()
        let english = rows[0].title
        XCTAssertEqual(titles(english, in: rows, index), [english])

        try store.mutate { $0.appearance.language = .german }
        let german = rows[0].title
        XCTAssertNotEqual(german, english, "The test needs a stand-in that differs between the languages")
        XCTAssertEqual(titles(german, in: rows, index), [german])
        XCTAssertEqual(titles(english, in: rows, index), [])
    }

    func testOpeningThePalettePreparesThePageAndLeavingItLetsGo() async {
        let browser = PlaylistBrowserViewModel(
            api: MockBrowsingAPI(playlistResults: [], trackResults: [:]), cache: MockBrowsingCache())
        let header = PlaylistRowViewModel(PlaylistBrowsingTestFixtures.playlist(id: "p", name: "Big"))
        let rows = songs(["Alpha", "Beta"])
        browser.detailState = .loaded(.playlist(PlaylistDetailViewModel(playlist: header, tracks: rows)))
        let index = browser.paletteSearchIndex
        XCTAssertFalse(index.isReady(for: rows))

        index.prepare(tracks: rows, playlists: [header], currentUserID: nil)
        await index.waitForPreparation()
        XCTAssertTrue(index.isReady(for: rows))

        browser.detailState = .refreshing(.playlist(PlaylistDetailViewModel(playlist: header, tracks: rows)))
        XCTAssertTrue(index.isReady(for: rows), "The same songs were prepared again for a refresh")
        browser.detailState = .loading
        XCTAssertFalse(index.isReady(for: rows))
    }

    func testAPageLeftWhileItIsPreparedIsNotKept() async {
        let index = PaletteSearchIndex()
        let rows = songs(["Alpha", "Beta"])
        index.prepare(tracks: rows, playlists: [], currentUserID: nil)
        index.keep(only: nil)
        await index.waitForPreparation()
        XCTAssertFalse(index.isReady(for: rows))
    }

    func testAnAnswerForAPageLeftMeanwhileDoesNotBringItBack() async throws {
        let index = PaletteSearchIndex()
        let rows = songs(["Alpha", "Beta"])
        let api = MockBrowsingAPI(
            playlistResults: [],
            trackResults: [:],
            searchHandler: { _, _ in
                await index.keep(only: nil)
                return MusicSearchResults(tracks: [], artists: [], albums: [], playlists: [])
            })
        let results = try await PlaylistBrowserPaletteSearchBuilder.search(
            query: "alpha", category: .all, catalogProvider: api, environment: environment(), index: index,
            loadedContextTracks: rows, visiblePlaylists: [], currentUserID: nil)
        XCTAssertEqual(results.inPlaylistMatches.items().map(\.title), ["Alpha"])
        XCTAssertFalse(index.isReady(for: rows))
    }
}
