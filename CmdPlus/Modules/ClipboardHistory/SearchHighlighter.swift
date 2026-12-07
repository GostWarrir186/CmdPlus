import SwiftUI

/// Highlights search matches in text.
enum SearchHighlighter {
    /// Flattens newlines and trims to `limit` characters. If the first match is far
    /// from the start, shows a snippet around it instead.
    static func preview(of text: String, terms: [String], limit: Int = 300) -> String {
        // A row shows a few hundred characters at most, so only look at a window of
        // the text around the first match. Flattening a whole 1 MB text on every
        // redraw made scrolling the list stutter.
        let (window, cutStart, cutEnd) = self.window(of: text, terms: terms, radius: limit * 2)
        var snippet = flatPreview(of: window, terms: terms, limit: limit)
        if cutStart && !snippet.hasPrefix("…") { snippet = "…" + snippet }
        if cutEnd && !snippet.hasSuffix("…") { snippet += "…" }
        return snippet
    }

    /// Up to `radius` characters on each side of the first match (or from the start).
    private static func window(of text: String, terms: [String], radius: Int) -> (Substring, cutStart: Bool, cutEnd: Bool) {
        let firstMatch = terms
            .compactMap { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) }
            .map(\.lowerBound)
            .min() ?? text.startIndex
        let start = text.index(firstMatch, offsetBy: -radius, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(firstMatch, offsetBy: radius, limitedBy: text.endIndex) ?? text.endIndex
        return (text[start..<end], start > text.startIndex, end < text.endIndex)
    }

    private static func flatPreview(of text: Substring, terms: [String], limit: Int) -> String {
        let flat = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        let firstMatch = terms
            .compactMap { flat.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) }
            .map(\.lowerBound)
            .min()

        var start = flat.startIndex
        var prefix = ""
        if let firstMatch, flat.distance(from: flat.startIndex, to: firstMatch) > 80 {
            start = flat.index(firstMatch, offsetBy: -30)
            prefix = "…"
        }
        let end = flat.index(start, offsetBy: limit, limitedBy: flat.endIndex) ?? flat.endIndex
        let suffix = end < flat.endIndex ? "…" : ""
        return prefix + flat[start..<end] + suffix
    }

    static func highlight(_ text: String, terms: [String]) -> AttributedString {
        var ranges: [Range<String.Index>] = []
        for term in terms where !term.isEmpty {
            var searchRange = text.startIndex..<text.endIndex
            while let found = text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive], range: searchRange) {
                ranges.append(found)
                searchRange = found.upperBound..<text.endIndex
            }
        }
        guard !ranges.isEmpty else { return AttributedString(text) }
        ranges.sort { $0.lowerBound < $1.lowerBound }

        var result = AttributedString()
        var cursor = text.startIndex
        for range in ranges {
            // Matches can overlap — only highlight the part not highlighted yet.
            let start = max(range.lowerBound, cursor)
            guard start < range.upperBound else { continue }
            result += AttributedString(text[cursor..<start])
            var match = AttributedString(text[start..<range.upperBound])
            match.inlinePresentationIntent = .stronglyEmphasized
            match.backgroundColor = Color.yellow.opacity(0.45)
            result += match
            cursor = range.upperBound
        }
        result += AttributedString(text[cursor...])
        return result
    }
}
