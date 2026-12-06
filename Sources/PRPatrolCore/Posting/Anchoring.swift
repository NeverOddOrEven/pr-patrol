import CryptoKit
import Foundation

public enum QuoteText {
    static func normalize(_ line: some StringProtocol) -> String {
        line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The quote's lines, with whitespace evened out and blank lines at either end dropped.
    static func lines(_ quote: String) -> [String] {
        var lines = quote.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(normalize)
        while lines.first?.isEmpty == true { lines.removeFirst() }
        while lines.last?.isEmpty == true { lines.removeLast() }
        return lines
    }

    /// Identifies a finding across reviews. Wording is left out because agents reword (SPEC §8.1).
    public static func fingerprint(path: String, category: String, quote: String) -> String {
        let text = [path, category.lowercased(), lines(quote).filter { !$0.isEmpty }.joined(separator: "\n")]
            .joined(separator: "\0")
        return SHA256.hash(data: Data(text.utf8)).prefix(10).map { String(format: "%02x", $0) }.joined()
    }
}

public struct Anchor: Equatable, Sendable {
    public var start: Int?
    public var end: Int
    /// Set when the reported lines didn't hold the quote.
    public var corrected: Bool
}

public enum AnchorCorrector {
    /// Finds the lines a finding quotes, nearest to where it said they were.
    /// - Parameters:
    ///   - file: The file at the head for `RIGHT` findings, at the merge base for `LEFT`.
    ///   - preferred: Lines in the PR's hunks, searched first.
    public static func locate(_ finding: ReviewFinding, in file: [String], preferred: Set<Int>) -> Anchor? {
        let normalized = file.map(QuoteText.normalize)
        let quote = QuoteText.lines(finding.quote)
        guard !quote.isEmpty else { return nil }
        // Agents sometimes quote lines with their diff markers still on.
        let marker: Character = finding.side == .left ? "-" : "+"
        let stripped = quote.allSatisfy { $0.first == marker } ? quote.map { QuoteText.normalize($0.dropFirst()) } : nil

        var matches: [ClosedRange<Int>] = []
        for candidate in [quote, stripped].compactMap({ $0 }) where matches.isEmpty {
            matches = find(candidate, in: normalized, exactly: true)
            if matches.isEmpty { matches = find(candidate, in: normalized, exactly: false) }
        }
        let reportedStart = finding.startLine ?? finding.line
        if let hit = matches.first(where: { $0.upperBound == finding.line })
            ?? matches.first(where: { $0.lowerBound == reportedStart }) {
            // A quote of several lines says more precisely where it is than a range that doesn't hold it.
            let held = finding.startLine != nil && reportedStart <= hit.lowerBound && hit.upperBound <= finding.line
            if hit.count == 1 || held { return Anchor(start: finding.startLine, end: finding.line, corrected: false) }
            return Anchor(start: hit.lowerBound, end: hit.upperBound, corrected: hit.upperBound != finding.line)
        }
        let inDiff = matches.filter { match in match.allSatisfy(preferred.contains) }
        guard let best = (inDiff.isEmpty ? matches : inDiff).min(by: {
            abs($0.upperBound - finding.line) < abs($1.upperBound - finding.line)
        }) else { return nil }
        if best.count > 1 { return Anchor(start: best.lowerBound, end: best.upperBound, corrected: true) }
        // A one-line quote of a longer range moves the whole range with it.
        let length = finding.line - reportedStart
        let start = length > 0 ? max(1, best.upperBound - length) : nil
        return Anchor(start: start, end: best.upperBound, corrected: true)
    }

    private static func find(_ quote: [String], in file: [String], exactly: Bool) -> [ClosedRange<Int>] {
        guard quote.count <= file.count else { return [] }
        // A fragment too short to be distinctive would match anywhere.
        if !exactly, quote.joined().count < 6 { return [] }
        return (0...(file.count - quote.count)).compactMap { position in
            let found = quote.indices.allSatisfy { offset in
                let line = file[position + offset]
                let wanted = quote[offset]
                if exactly { return line == wanted }
                if quote.count == 1 { return line.contains(wanted) }
                if offset == 0 { return line.hasSuffix(wanted) }
                if offset == quote.count - 1 { return line.hasPrefix(wanted) }
                return line == wanted
            }
            return found ? (position + 1)...(position + quote.count) : nil
        }
    }
}

/// `**` crosses directories, `*` and `?` stay within one.
public struct PathGlob: Sendable {
    private let pattern: String

    public init(_ glob: String) {
        var result = "^"
        var rest = glob[...]
        while !rest.isEmpty {
            if rest.hasPrefix("**/") {
                result += "(?:.*/)?"
                rest = rest.dropFirst(3)
            } else if rest.hasPrefix("**") {
                result += ".*"
                rest = rest.dropFirst(2)
            } else {
                let character = rest.removeFirst()
                switch character {
                case "*": result += "[^/]*"
                case "?": result += "[^/]"
                default: result += NSRegularExpression.escapedPattern(for: String(character))
                }
            }
        }
        pattern = result + "$"
    }

    public func matches(_ path: String) -> Bool {
        path.range(of: pattern, options: .regularExpression) != nil
    }
}
