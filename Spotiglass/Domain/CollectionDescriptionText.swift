import Foundation

/// The text a playlist or album page shows under its header (#1178), as plain readable text.
/// Spotify sends a playlist's description as HTML (links to other playlists, `&amp;`, `&#x27;`),
/// and Apple Music's notes may carry tags too: the tags go, the entities become their characters,
/// and blank text is no text, so the page shows nothing rather than an empty line.
enum CollectionDescriptionText {
    static func plain(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        var text = raw.replacingOccurrences(of: "\r\n", with: "\n")
        // A line break or a paragraph keeps its break; every other tag goes with its brackets.
        text = text.replacingOccurrences(
            of: "<br\\s*/?>|</p\\s*>", with: "\n", options: [.regularExpression, .caseInsensitive])
        // Only a real tag (a name right after the bracket): Apple Music sends the text a user typed
        // in Music as it is, so a "<3" or "a < b > c" there is theirs and stays.
        text = text.replacingOccurrences(of: "</?[a-zA-Z][^<>]*>", with: "", options: .regularExpression)
        // Entities last: an escaped tag (`&lt;b&gt;`) is text the owner typed and stays.
        text = decodingEntities(text)
        text = text.replacingOccurrences(of: "[ \\t\u{00A0}]+", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: " *\\n *", with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "\\n{3,}", with: "\n\n", options: .regularExpression)
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    private static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}",
        "ndash": "\u{2013}", "mdash": "\u{2014}", "hellip": "\u{2026}",
        "lsquo": "\u{2018}", "rsquo": "\u{2019}", "ldquo": "\u{201C}", "rdquo": "\u{201D}",
    ]

    private static let entityPattern = try! NSRegularExpression(
        pattern: "&(#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6}|[a-zA-Z]{2,8});")

    private static func decodingEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        let source = text as NSString
        var result = ""
        var last = 0
        for match in entityPattern.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            result += source.substring(with: NSRange(location: last, length: match.range.location - last))
            let name = source.substring(with: match.range(at: 1))
            if let character = character(forEntity: name) {
                result += character
            } else {
                // Not an entity this knows: left as it was written.
                result += source.substring(with: match.range)
            }
            last = match.range.location + match.range.length
        }
        result += source.substring(from: last)
        return result
    }

    private static func character(forEntity name: String) -> String? {
        guard name.hasPrefix("#") else { return namedEntities[name.lowercased()] }
        let digits = name.dropFirst()
        let value =
            digits.first == "x" || digits.first == "X"
            ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits, radix: 10)
        return value.flatMap(Unicode.Scalar.init).map { String(Character($0)) }
    }
}
