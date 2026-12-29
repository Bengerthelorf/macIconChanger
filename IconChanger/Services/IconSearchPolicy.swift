import Foundation

struct IconSearchResult: Sendable {
    let icons: [IconRes]
    let isComplete: Bool
    let stopsAlternateQueries: Bool

    init(icons: [IconRes], isComplete: Bool = true, stopsAlternateQueries: Bool = false) {
        self.icons = icons
        self.isComplete = isComplete && !stopsAlternateQueries
        self.stopsAlternateQueries = stopsAlternateQueries
    }
}

enum IconSearchPolicy {
    private static let builtInAliases = [
        "discord ptb": "discord",
        "pycharm professional edition": "pycharm",
    ]
    private static let foldingLocale = Locale(identifier: "en_US_POSIX")

    static func normalizedQuery(_ query: String) -> String {
        let normalized = query
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: foldingLocale)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        return builtInAliases[normalized] ?? normalized
    }

    static func hasStrongMatch(_ icons: [IconRes], query: String) -> Bool {
        let query = SearchName(query)
        guard !query.text.isEmpty else { return false }
        return icons.contains { icon in
            switch SearchName(icon.appName).relevance(to: query) {
            case .exact, .words: return true
            default: return false
            }
        }
    }

    static func rankAndDeduplicate(_ icons: [IconRes], queries: [String]) -> [IconRes] {
        let queries = queries.map(SearchName.init).filter { !$0.text.isEmpty }
        let ranked = icons.compactMap { icon -> RankedIcon? in
            let name = SearchName(icon.appName)
            let matches = queries.enumerated().compactMap { index, query -> Match? in
                guard let relevance = name.relevance(to: query) else { return nil }
                return Match(relevance: relevance.rawValue, queryIndex: index)
            }
            guard let match = matches.min() else { return nil }
            return RankedIcon(icon: icon, match: match)
        }.sorted {
            if $0.match != $1.match { return $0.match < $1.match }
            if $0.icon.downloads != $1.icon.downloads { return $0.icon.downloads > $1.icon.downloads }
            if $0.icon.id != $1.icon.id { return $0.icon.id < $1.icon.id }
            if $0.icon.appName != $1.icon.appName { return $0.icon.appName < $1.icon.appName }
            return $0.icon.icnsUrl.absoluteString < $1.icon.icnsUrl.absoluteString
        }
        var seen = Set<String>()
        return ranked.map(\.icon).filter { seen.insert($0.id).inserted }
    }

    private enum Relevance: Int {
        case exact
        case words
        case prefix
        case typo
    }

    private struct Match: Comparable {
        let relevance: Int
        let queryIndex: Int

        static func < (lhs: Self, rhs: Self) -> Bool {
            (lhs.relevance, lhs.queryIndex) < (rhs.relevance, rhs.queryIndex)
        }
    }

    private struct RankedIcon {
        let icon: IconRes
        let match: Match
    }

    private struct SearchName {
        let text: String
        let words: [Substring]

        init(_ name: String) {
            text = IconSearchPolicy.normalizedQuery(name)
                .folding(options: .diacriticInsensitive, locale: IconSearchPolicy.foldingLocale)
            words = text.split { character in
                !character.isLetter && !character.isNumber && character != "+" && character != "#"
            }
        }

        func relevance(to query: SearchName) -> Relevance? {
            if text == query.text { return .exact }
            guard let finalWord = query.words.last else { return nil }
            if let remaining = remainingWords(afterMatching: query.words.dropLast()) {
                if remaining.contains(finalWord) { return .words }
                if finalWord.count >= 4, remaining.contains(where: { $0.hasPrefix(finalWord) }) {
                    return .prefix
                }
            }
            guard words.count == query.words.count else { return nil }
            let differences = zip(query.words, words).filter { $0.0 != $0.1 }
            guard differences.count == 1, let (expected, actual) = differences.first,
                  expected.count >= 4, Self.isSingleEdit(expected, actual) else { return nil }
            return .typo
        }

        private func remainingWords(afterMatching expectedWords: ArraySlice<Substring>) -> [Substring]? {
            var remaining = words
            for word in expectedWords {
                guard let index = remaining.firstIndex(of: word) else { return nil }
                remaining.remove(at: index)
            }
            return remaining
        }

        private static func isSingleEdit(_ expected: Substring, _ actual: Substring) -> Bool {
            let left = Array(expected)
            let right = Array(actual)
            guard abs(left.count - right.count) <= 1 else { return false }
            if left.count == right.count {
                let differences = left.indices.filter { left[$0] != right[$0] }
                if differences.count == 1 { return true }
                guard differences.count == 2, let first = differences.first,
                      let second = differences.last, first + 1 == second else { return false }
                return left[first] == right[second] && left[second] == right[first]
            }
            let shorter = left.count < right.count ? left : right
            let longer = left.count < right.count ? right : left
            let firstDifference = shorter.indices.first { shorter[$0] != longer[$0] } ?? shorter.count
            return shorter.dropFirst(firstDifference).elementsEqual(longer.dropFirst(firstDifference + 1))
        }
    }
}

// MARK: - API Error Types

enum APIError: Error, LocalizedError {
    case rateLimitExceeded(used: Int, limit: Int)
    case requestTimeout
    case apiKeyMissing
    case keychainUnavailable
    case httpError(statusCode: Int, message: String)
    case noResults
    case networkError(String)

    // Another spelling cannot fix an account or service-wide restriction.
    var stopsAlternateQueries: Bool {
        switch self {
        case .rateLimitExceeded, .apiKeyMissing, .keychainUnavailable: return true
        case .httpError(let status, _): return [401, 403, 429].contains(status)
        default: return false
        }
    }

    var isNonRetryable: Bool {
        switch self {
        case .rateLimitExceeded, .apiKeyMissing, .keychainUnavailable, .noResults:
            return true
        case .httpError(let status, _):
            return (400..<500).contains(status) && status != 408
        default:
            return false
        }
    }

    var errorDescription: String? {
        switch self {
        case .rateLimitExceeded(let used, let limit):
            return String(format: NSLocalizedString("Monthly API query limit reached (%d/%d). Resets on the 1st of next month.", comment: "API rate limit error"), used, limit)
        case .requestTimeout:
            return NSLocalizedString("Request timed out. Check your network connection or increase the timeout in Settings.", comment: "API timeout error")
        case .apiKeyMissing:
            return NSLocalizedString("API key not configured. Add your macosicons.com API key in Settings.", comment: "API key missing error")
        case .keychainUnavailable:
            return NSLocalizedString("Couldn’t read the macOSicons API key from Keychain. Retry to allow access.", comment: "Keychain access unavailable")
        case .httpError(let statusCode, let message):
            if statusCode == 429 {
                return NSLocalizedString("Too many requests. The API server is rate-limiting you. Try again later.", comment: "API 429 error")
            }
            return String(format: NSLocalizedString("API error (HTTP %d): %@", comment: "API HTTP error"), statusCode, message)
        case .noResults:
            return NSLocalizedString("No icons found for this search.", comment: "API no results")
        case .networkError(let message):
            return String(format: NSLocalizedString("Network error: %@", comment: "Network error"), message)
        }
    }
}
