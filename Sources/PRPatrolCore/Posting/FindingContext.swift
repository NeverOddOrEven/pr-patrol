import Foundation

/// How sure an agent said it was, in the three steps the Findings tab shows.
public enum Confidence: Int, Comparable, Sendable {
    case low, medium, high

    public init?(_ value: Double?) {
        guard let value else { return nil }
        self = value >= 0.8 ? .high : value >= 0.5 ? .medium : .low
    }

    public static func < (lhs: Confidence, rhs: Confidence) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// The part of a diff a finding is about, for checking it without leaving the app. Text only: it is
/// the pull request's own content.
public struct HunkExcerpt: Equatable, Sendable {
    public struct Row: Equatable, Sendable {
        public var kind: DiffLine.Kind
        public var old: Int?
        public var new: Int?
        public var text: String
        /// Whether the finding quotes this line.
        public var quoted: Bool
    }

    public var header: String
    public var rows: [Row]
    /// Whether lines before or after the rows were left out of a long hunk.
    public var cutBefore: Bool
    public var cutAfter: Bool

    public init(header: String, rows: [Row], cutBefore: Bool = false, cutAfter: Bool = false) {
        self.header = header
        self.rows = rows
        self.cutBefore = cutBefore
        self.cutAfter = cutAfter
    }
}

public enum FindingContext {
    static let margin = 6

    /// The hunk holding the quoted lines, trimmed to a few lines either side of them. Nil when the quote
    /// isn't in the diff, which is the case for a finding in the body.
    public static func excerpt(for finding: ReviewFinding, anchor: Anchor?, in diff: UnifiedDiff) -> HunkExcerpt? {
        guard let file = diff.file(finding.path) else { return nil }
        let end = anchor?.end ?? finding.line
        let start = anchor?.start ?? finding.startLine ?? end
        let side = finding.side
        func number(_ line: DiffLine) -> Int? { side == .left ? line.old : line.new }

        guard let hunk = file.hunks.first(where: { $0.lines.contains { number($0) == end } }) else { return nil }
        let lines = hunk.lines
        let quoted = lines.indices.filter { index in
            guard let value = number(lines[index]), (start...max(start, end)).contains(value) else { return false }
            // The other side's lines sit between these ones without being part of them.
            return side == .left ? lines[index].kind != .added : lines[index].kind != .removed
        }
        guard let first = quoted.first, let last = quoted.last else { return nil }
        let from = max(0, first - margin)
        let to = min(lines.count - 1, last + margin)
        let rows = lines[from...to].enumerated().map { offset, line in
            HunkExcerpt.Row(kind: line.kind, old: line.old, new: line.new, text: line.text, quoted: quoted.contains(from + offset))
        }
        return HunkExcerpt(
            header: "@@ -\(hunk.oldStart),\(hunk.oldCount) +\(hunk.newStart),\(hunk.newCount) @@",
            rows: rows, cutBefore: from > 0, cutAfter: to < lines.count - 1
        )
    }

    /// A suggestion as the change it would make: the quoted lines out, the suggestion in.
    public static func suggestionRows(quote: String, suggestion: String) -> [HunkExcerpt.Row] {
        let removed = QuoteText.lines(quote).map { HunkExcerpt.Row(kind: .removed, old: nil, new: nil, text: $0, quoted: true) }
        let added = suggestion.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map { HunkExcerpt.Row(kind: .added, old: nil, new: nil, text: String($0), quoted: false) }
        return removed + added
    }
}

/// Where to send someone to see a finding's line, built from names only.
public enum FindingLinks {
    /// A permalink to the line at the commit the review was made on. The path comes from an agent that
    /// read a pull request, so it is encoded rather than trusted.
    public static func github(prURL: String, path: String, line: Int, sha: String) -> URL? {
        guard let marker = prURL.range(of: "/pull/", options: .backwards), line > 0,
              sha.wholeMatch(of: /[0-9a-f]{7,64}/) != nil
        else { return nil }
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "?#%"))
        let segments = path.split(separator: "/", omittingEmptySubsequences: false).map {
            $0.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        }
        guard !segments.isEmpty, !segments.contains(where: \.isEmpty) else { return nil }
        guard let url = URL(string: String(prURL[..<marker.lowerBound]) + "/blob/\(sha)/" + segments.joined(separator: "/") + "#L\(line)"),
              ["https", "http"].contains(url.scheme)
        else { return nil }
        return url
    }

    /// GitHub's comparison of two commits, from the pull request's address, so that it works for any host.
    public static func compare(prURL: String, from old: String, to new: String) -> URL? {
        guard let marker = prURL.range(of: "/pull/", options: .backwards),
              [old, new].allSatisfy({ $0.wholeMatch(of: /[0-9a-f]{7,64}/) != nil })
        else { return nil }
        guard let url = URL(string: String(prURL[..<marker.lowerBound]) + "/compare/\(old)...\(new)"),
              ["https", "http"].contains(url.scheme)
        else { return nil }
        return url
    }

    /// An editor named in the settings: a full path, or a name looked for in the usual application folders.
    public static func editorApplication(named name: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !name.contains("..") else { return nil }
        var candidates: [String]
        if name.hasPrefix("/") {
            candidates = [name]
        } else if name.contains("/") {
            return nil
        } else {
            let bundle = name.hasSuffix(".app") ? name : name + ".app"
            candidates = ["/Applications/\(bundle)", "/System/Applications/\(bundle)", home.appending(path: "Applications/\(bundle)").path]
        }
        return candidates.map { URL(filePath: $0) }.first {
            $0.pathExtension == "app" && FileManager.default.fileExists(atPath: $0.path)
        }
    }

    /// What Open in Editor opens a file with. Never the file's own handler: for a file from a pull request that can
    /// be Terminal, or the file itself.
    public enum Editor: Equatable, Sendable {
        case application(URL)
        case reveal
        case missing(String)
    }

    /// `plainText` is the system's application for plain text, which the caller asks the workspace for.
    public static func editor(
        named name: String?, plainText: URL?, home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Editor {
        if let name, !name.isEmpty {
            return editorApplication(named: name, home: home).map(Editor.application) ?? .missing(name)
        }
        return plainText.map(Editor.application) ?? .reveal
    }

    /// The regular file in the worktree that the path leads to once links are followed, if it really is inside it.
    public static func worktreeFile(path: String, worktree: URL) -> URL? {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.hasPrefix("~") else { return nil }
        let url = worktree.appending(path: path)
        guard AppPaths.isContained(url, in: worktree), let real = realpath(url.path, nil) else { return nil }
        defer { free(real) }
        var info = stat()
        guard lstat(real, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return URL(filePath: String(cString: real))
    }
}
