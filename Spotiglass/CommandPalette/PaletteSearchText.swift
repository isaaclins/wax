import Foundation

/// The names of a list's rows, lowercased once, so a letter typed in the palette looks through them
/// without preparing 10,000 songs again: that held every letter back by 90 ms at 5,000 songs and
/// 180 ms at 10,000.
///
/// ``hits(for:)`` finds and ranks exactly the rows ``CommandPaletteItem/score(for:)`` does. It searches
/// bytes, and that is only equal to comparing `String`s because of how it is used:
/// - **Leaving a row out.** Two strings Swift calls equal have the same canonical decomposition, so a
///   text that holds the query, in any spelling, holds the query's decomposed bytes. Spaces are taken
///   out of both sides, as the loosest rank does, which can only let more through.
/// - **Ranking a row.** Bytes rank it only where the query and the text around it are printable ASCII:
///   each such byte is one character of its own and has no other spelling. Everything else (accents,
///   ß, İ, emoji, CJK, line breaks) is ranked by ``rank(of:inLowercased:)``, the comparison
///   `score(for:)` itself uses.
struct PaletteSearchText: Sendable {
    struct Hit: Equatable {
        let row: Int
        /// As ``CommandPaletteItem/score(for:)`` counts it: lower is better.
        let score: Int
    }

    /// One text of a row. Its bytes start where the field before it ends.
    private struct Field {
        let row: Int32
        let loweredEnd: Int32
        /// Where its ``separator`` stands in ``squeezed``.
        let squeezedEnd: Int32
        let isPlain: Bool
        let isSubtitle: Bool
    }

    private var fields: [Field] = []
    /// Every field's text, lowercased.
    private var lowered: [UInt8] = []
    /// The same texts in canonical decomposition and without spaces, each closed by ``separator``.
    private var squeezed: [UInt8] = []

    /// Never part of UTF-8, so no query is found across two fields.
    private static let separator: UInt8 = 0xFF
    private static let space: UInt8 = 0x20

    /// Adds the texts one row is found by. Rows come in the order of their list.
    mutating func append(row: Int, names: [String], subtitle: String? = nil) {
        for (index, name) in names.enumerated()
        // A song with one artist has the name twice, as its subtitle and as its artist.
        where !names[..<index].contains(where: { $0.utf8.elementsEqual(name.utf8) }) {
            append(name, row: row, isSubtitle: false)
        }
        if let subtitle { append(subtitle, row: row, isSubtitle: true) }
    }

    private mutating func append(_ text: String, row: Int, isSubtitle: Bool) {
        var isPlain = appendPlain(text)
        if !isPlain {
            let text = text.lowercased()
            isPlain = appendPlain(text)
            if !isPlain {
                lowered.append(contentsOf: text.utf8)
                squeezed.append(contentsOf: Self.squeeze(text))
            }
        }
        fields.append(
            Field(
                row: Int32(row), loweredEnd: Int32(lowered.count), squeezedEnd: Int32(squeezed.count),
                isPlain: isPlain, isSubtitle: isSubtitle))
        squeezed.append(Self.separator)
    }

    /// Adds a printable ASCII text, lowercased byte by byte; `false`, and nothing added, for any other.
    private mutating func appendPlain(_ text: String) -> Bool {
        text.utf8.withContiguousStorageIfAvailable { bytes in
            guard bytes.allSatisfy(Self.isPlain) else { return false }
            for byte in bytes {
                let letter = (0x41...0x5A).contains(byte) ? byte | 0x20 : byte
                lowered.append(letter)
                if letter != Self.space { squeezed.append(letter) }
            }
            return true
        } ?? false
    }

    private static func isPlain(_ byte: UInt8) -> Bool { (0x20...0x7E).contains(byte) }

    private static func squeeze(_ text: String) -> [UInt8] {
        text.decomposedStringWithCanonicalMapping.utf8.filter { $0 != space }
    }

    /// The rows that match `query`, in the order of their list. An empty query has none.
    func hits(for query: String) -> [Hit] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let sought = Self.squeeze(needle)
        guard !sought.isEmpty else { return [] }
        let needleBytes = Array(needle.utf8)
        let needleIsPlain = needleBytes.allSatisfy(Self.isPlain)
        let needleIsOneWord = needleBytes.allSatisfy(Self.isWordByte)

        var hits: [Hit] = []
        squeezed.withUnsafeBytes { squeezed in
            lowered.withUnsafeBytes { lowered in
                var index = 0
                var from = 0
                while let found = Self.firstIndex(of: sought, in: squeezed, from: from) {
                    while Int(fields[index].squeezedEnd) <= found { index += 1 }
                    let field = fields[index]
                    from = Int(field.squeezedEnd) + 1
                    let start = index == 0 ? 0 : Int(fields[index - 1].loweredEnd)
                    let text = UnsafeRawBufferPointer(rebasing: lowered[start..<Int(field.loweredEnd)])
                    let known =
                        needleIsPlain && (field.isPlain || needleIsOneWord)
                        ? Self.byteRank(of: needleBytes, isOneWord: needleIsOneWord, in: text, isPlain: field.isPlain)
                        : nil
                    let rank = known ?? Self.rank(of: needle, inLowercased: String(decoding: text, as: UTF8.self))
                    guard let rank else { continue }
                    let score = field.isSubtitle ? rank + Self.subtitleMatchPenalty : rank
                    if let last = hits.last, last.row == Int(field.row) {
                        if score < last.score { hits[hits.count - 1] = Hit(row: last.row, score: score) }
                    } else {
                        hits.append(Hit(row: Int(field.row), score: score))
                    }
                }
            }
        }
        return hits
    }

    private static func firstIndex(of needle: [UInt8], in bytes: UnsafeRawBufferPointer, from: Int) -> Int? {
        guard let base = bytes.baseAddress, from < bytes.count else { return nil }
        guard let found = memmem(base + from, bytes.count - from, needle, needle.count) else { return nil }
        return UnsafeRawPointer(found) - base
    }

    private static func isWordByte(_ byte: UInt8) -> Bool {
        (0x61...0x7A).contains(byte) || (0x30...0x39).contains(byte)
    }

    /// ``rank(of:inLowercased:)`` told from the bytes alone, or `nil` where they don't settle it.
    ///
    /// The needle is printable ASCII, and the text holds it at least without its spaces. In a text that
    /// isn't all ASCII the needle is letters and digits only, which nothing else is spelled like once
    /// lowercased. There a place counts only with ASCII on both sides: an accent after it would belong
    /// to its last letter, and a few scripts have marks that join the letter behind them.
    private static func byteRank(
        of needle: [UInt8], isOneWord: Bool, in text: UnsafeRawBufferPointer, isPlain: Bool
    ) -> Int? {
        func isAlone(_ index: Int) -> Bool { !text.indices.contains(index) || Self.isPlain(text[index]) }
        var from = 0
        var isContained = false
        var isSettled = true
        while let found = firstIndex(of: needle, in: text, from: from) {
            from = found + 1
            guard isAlone(found + needle.count), isAlone(found - 1), isAlone(found - 2) else {
                if found == 0 { return nil }
                isSettled = false
                continue
            }
            if found == 0 { return text.count == needle.count ? 0 : 1 }
            isContained = true
            // A word holds letters and numbers only, so a needle with anything else starts none.
            guard isOneWord else { break }
            if !isWordByte(text[found - 1]) { return 2 }
        }
        guard isSettled, isPlain || isContained else { return nil }
        return isContained ? 3 : 4
    }

    /// One more than the worst ``rank(of:inLowercased:)``, so subtitle matches sort after every name match.
    static let subtitleMatchPenalty = 5

    /// 0 exact, 1 prefix, 2 a word starts with it, 3 contained, 4 contained ignoring spaces.
    static func rank(of needle: String, inLowercased text: String) -> Int? {
        if text == needle { return 0 }
        if text.hasPrefix(needle) { return 1 }
        if text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(where: { $0.hasPrefix(needle) }) {
            return 2
        }
        if text.contains(needle) { return 3 }
        let condensed = text.replacingOccurrences(of: " ", with: "")
        if condensed.contains(needle.replacingOccurrences(of: " ", with: "")) { return 4 }
        return nil
    }
}
