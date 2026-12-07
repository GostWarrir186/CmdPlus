import Foundation
import Testing
@testable import CmdPlus

@Suite("Word search")
struct HistorySearchTests {
    private let items: [ClipboardItem] = [
        ClipboardItem(kind: .text, text: "Встреча с командой в пятницу"),
        ClipboardItem(kind: .text, text: "Купить молоко и хлеб", sourceAppName: "Notes"),
        ClipboardItem(kind: .text, text: "Pull request ready for review"),
        ClipboardItem(kind: .files, filePaths: ["/Users/me/Documents/Отчёт.pdf"]),
        ClipboardItem(kind: .image, imageFile: "abc.png", sourceAppName: "Preview"),
    ]

    private func search(_ query: String, filter: HistoryViewModel.Filter = .all) -> [ClipboardItem] {
        HistoryViewModel.filter(items, by: filter, terms: HistoryViewModel.terms(from: query))
    }

    @Test("Query splits into words on spaces and newlines")
    func splitsTerms() {
        #expect(HistoryViewModel.terms(from: "  молоко   хлеб\nкупить ") == ["молоко", "хлеб", "купить"])
        #expect(HistoryViewModel.terms(from: "   ").isEmpty)
    }

    @Test("Empty query shows everything")
    func emptyQuery() {
        #expect(search("").count == items.count)
    }

    @Test("Words match in any order, case-insensitive")
    func anyOrderCaseInsensitive() {
        #expect(search("ХЛЕБ купить").map(\.text) == ["Купить молоко и хлеб"])
        #expect(search("review PULL").count == 1)
    }

    @Test("An item must contain every word")
    func allTermsRequired() {
        #expect(search("молоко пятницу").isEmpty)
    }

    @Test("Partial words match")
    func partialWord() {
        #expect(search("команд").map(\.text) == ["Встреча с командой в пятницу"])
    }

    @Test("Searches file paths and app names")
    func searchesPathsAndApps() {
        #expect(search("отчёт").map(\.kind) == [.files])
        #expect(search("notes").map(\.text) == ["Купить молоко и хлеб"])
        #expect(search("preview").map(\.kind) == [.image])
    }

    @Test("Type filters", arguments: [
        (HistoryViewModel.Filter.text, 3),
        (.images, 1),
        (.files, 1),
        (.pinned, 0),
        (.all, 5),
    ])
    func filters(filter: HistoryViewModel.Filter, expectedCount: Int) {
        #expect(search("", filter: filter).count == expectedCount)
    }

    @Test("Filter and search combine")
    func filterAndQuery() {
        #expect(search("молоко", filter: .files).isEmpty)
        #expect(search("молоко", filter: .text).count == 1)
    }

    @Test("Pinned items come first; the rest keep their order")
    func pinnedFirst() {
        var list = items
        list[2].isPinned = true
        let result = HistoryViewModel.filter(list, by: .all, terms: [])
        #expect(result.first?.id == list[2].id)
        #expect(result.dropFirst().map(\.id) == list.filter { !$0.isPinned }.map(\.id))
    }

    @Test("Highlighting marks every match")
    func highlight() {
        let text = "Кот и котёнок, КОТ"
        let attributed = SearchHighlighter.highlight(text, terms: ["кот"])
        let highlighted = attributed.runs
            .filter { $0.inlinePresentationIntent == .stronglyEmphasized }
            .map { String(attributed[$0.range].characters) }
        #expect(highlighted == ["Кот", "кот", "КОТ"])
        #expect(String(attributed.characters) == text)
    }

    @Test("Overlapping matches don't break the text")
    func overlappingHighlight() {
        let text = "abcdef"
        let attributed = SearchHighlighter.highlight(text, terms: ["abc", "bcd"])
        #expect(String(attributed.characters) == text)
    }

    @Test("Preview shows a snippet around a distant match")
    func previewAroundMatch() {
        let text = String(repeating: "слово ", count: 40) + "ЦЕЛЬ в конце"
        let preview = SearchHighlighter.preview(of: text, terms: ["цель"], limit: 100)
        #expect(preview.hasPrefix("…"))
        #expect(preview.contains("ЦЕЛЬ"))
    }
}

@Suite("Search on big texts")
struct BigTextSearchTests {
    @Test("Preview of a huge text only shows a short snippet around the match")
    func hugePreview() {
        let filler = String(repeating: "lorem ipsum dolor\n", count: 50_000)
        let text = filler + "needle here" + filler
        let preview = SearchHighlighter.preview(of: text, terms: ["needle"], limit: 120)
        #expect(preview.hasPrefix("…"))
        #expect(preview.hasSuffix("…"))
        #expect(preview.contains("needle here"))
        #expect(preview.count <= 122)
        #expect(!preview.contains("\n"))
    }

    @Test("Preview without terms starts at the beginning")
    func startPreview() {
        let text = "first line\nsecond line\n" + String(repeating: "x", count: 10_000)
        let preview = SearchHighlighter.preview(of: text, terms: [], limit: 30)
        #expect(preview.hasPrefix("first line second line"))
        #expect(preview.hasSuffix("…"))
    }

    @Test("Search matches text, file paths and source app")
    func matches() {
        let item = ClipboardItem(kind: .files, filePaths: ["/Users/me/Report.pdf"], sourceAppName: "Finder")
        #expect(item.matches("report"))
        #expect(item.matches("finder"))
        #expect(!item.matches("notes"))
    }
}
