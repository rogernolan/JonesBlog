import SwiftUI

nonisolated struct JournalSearch: Equatable, Sendable {
    let query: String

    init?(_ text: String) {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }
        self.query = query
    }

    func results(in journal: TripDisplay) -> TripDisplay {
        // Resolve the normal day routes before filtering out intervening days.
        var result = TripDisplay.re_sorted(journal, newestFirst: false)
        result.days = result.days.reversed().filter { day in
            day.blogItems.contains { item in
                firstMatch(in: item.blogText) != nil
                    || firstMatch(in: item.location) != nil
                    || item.photos.contains { firstMatch(in: $0.caption) != nil }
            }
        }
        return result
    }

    private func firstMatch(in text: String, from start: String.Index? = nil) -> Range<String.Index>? {
        var cursor = start ?? text.startIndex
        while cursor < text.endIndex,
              let hit = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive],
                                   range: cursor..<text.endIndex), !hit.isEmpty {
            if hit.lowerBound == text.startIndex { return hit }
            let previous = text[text.index(before: hit.lowerBound)]
            if !previous.isLetter && !previous.isNumber { return hit }
            cursor = text.index(after: hit.lowerBound)
        }
        return nil
    }

    func highlighted(_ original: AttributedString) -> AttributedString {
        let text = String(original.characters)
        var result = original
        var cursor = text.startIndex
        while let hit = firstMatch(in: text, from: cursor),
              let start = AttributedString.Index(hit.lowerBound, within: result),
              let end = AttributedString.Index(hit.upperBound, within: result) {
            result[start..<end].backgroundColor = Color.yellow.opacity(0.45)
            cursor = hit.upperBound
        }
        return result
    }
}

extension EnvironmentValues {
    @Entry var journalSearch: JournalSearch? = nil
}
