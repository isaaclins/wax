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

    /// HTML's named entities a description may carry: the basic ones, all of Latin-1 (`&eacute;`,
    /// `&ouml;`, `&copy;`) and the usual typography (`&bull;`, `&euro;`, `&rsquo;`). Names are
    /// case-sensitive, as in HTML (`&Eacute;` is É, `&eacute;` é).
    private static let namedEntities: [String: String] = {
        var table: [String: String] = [
            "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'",
            "OElig": "\u{0152}", "oelig": "\u{0153}", "Scaron": "\u{0160}", "scaron": "\u{0161}",
            "Yuml": "\u{0178}", "fnof": "\u{0192}", "circ": "\u{02C6}", "tilde": "\u{02DC}",
            "ensp": "\u{2002}", "emsp": "\u{2003}", "thinsp": "\u{2009}", "zwnj": "\u{200C}",
            "zwj": "\u{200D}", "lrm": "\u{200E}", "rlm": "\u{200F}", "ndash": "\u{2013}",
            "mdash": "\u{2014}", "lsquo": "\u{2018}", "rsquo": "\u{2019}", "sbquo": "\u{201A}",
            "ldquo": "\u{201C}", "rdquo": "\u{201D}", "bdquo": "\u{201E}", "dagger": "\u{2020}",
            "Dagger": "\u{2021}", "bull": "\u{2022}", "hellip": "\u{2026}", "permil": "\u{2030}",
            "prime": "\u{2032}", "Prime": "\u{2033}", "lsaquo": "\u{2039}", "rsaquo": "\u{203A}",
            "euro": "\u{20AC}", "trade": "\u{2122}", "larr": "\u{2190}", "uarr": "\u{2191}",
            "rarr": "\u{2192}", "darr": "\u{2193}", "harr": "\u{2194}", "spades": "\u{2660}",
            "clubs": "\u{2663}", "hearts": "\u{2665}", "diams": "\u{2666}",
        ]
        // Latin-1's 96 names, in order from U+00A0.
        let latin1 = """
            nbsp iexcl cent pound curren yen brvbar sect uml copy ordf laquo not shy reg macr deg plusmn
            sup2 sup3 acute micro para middot cedil sup1 ordm raquo frac14 frac12 frac34 iquest Agrave
            Aacute Acirc Atilde Auml Aring AElig Ccedil Egrave Eacute Ecirc Euml Igrave Iacute Icirc Iuml
            ETH Ntilde Ograve Oacute Ocirc Otilde Ouml times Oslash Ugrave Uacute Ucirc Uuml Yacute THORN
            szlig agrave aacute acirc atilde auml aring aelig ccedil egrave eacute ecirc euml igrave
            iacute icirc iuml eth ntilde ograve oacute ocirc otilde ouml divide oslash ugrave uacute ucirc
            uuml yacute thorn yuml
            """
        for (offset, name) in latin1.split(whereSeparator: \.isWhitespace).enumerated() {
            table[String(name)] = Unicode.Scalar(UInt32(0xA0 + offset)).map { String(Character($0)) }
        }
        return table
    }()

    private static let entityPattern = try! NSRegularExpression(
        pattern: "&(#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6}|[a-zA-Z][a-zA-Z0-9]{1,7});")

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
        // `&AMP;` and the like still read: the basic ones are often written in capitals.
        guard name.hasPrefix("#") else { return namedEntities[name] ?? namedEntities[name.lowercased()] }
        let digits = name.dropFirst()
        let value =
            digits.first == "x" || digits.first == "X"
            ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits, radix: 10)
        return value.flatMap(Unicode.Scalar.init).map { String(Character($0)) }
    }
}
