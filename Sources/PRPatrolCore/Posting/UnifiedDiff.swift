import Foundation

public struct DiffLine: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case context, added, removed }
    public var kind: Kind
    public var old: Int?
    public var new: Int?
    public var text: String
}

public struct DiffHunk: Equatable, Sendable {
    public var oldStart: Int
    public var oldCount: Int
    public var newStart: Int
    public var newCount: Int
    public var lines: [DiffLine] = []

    /// The line numbers GitHub accepts comments on, on one side: removed lines on the left,
    /// added and context lines on the right.
    public func commentable(_ side: DiffSide) -> Set<Int> {
        Set(lines.compactMap { line in
            switch side {
            case .left: line.kind == .removed ? line.old : nil
            case .right: line.new
            }
        })
    }

    /// Every line number the hunk shows on one side.
    func shown(_ side: DiffSide) -> Set<Int> {
        Set(lines.compactMap { side == .left ? $0.old : $0.new })
    }
}

public struct FileDiff: Equatable, Sendable {
    public var oldPath: String?
    public var newPath: String?
    public var isBinary = false
    public var hunks: [DiffHunk] = []

    /// The name GitHub knows the file by in review comments.
    public var path: String { newPath ?? oldPath ?? "" }

    public func commentable(_ side: DiffSide) -> Set<Int> {
        hunks.reduce(into: []) { $0.formUnion($1.commentable(side)) }
    }

    func shown(_ side: DiffSide) -> Set<Int> {
        hunks.reduce(into: []) { $0.formUnion($1.shown(side)) }
    }

    /// Whether a comment may span these lines: both ends must be commentable within one hunk.
    public func allows(start: Int?, end: Int, side: DiffSide) -> Bool {
        hunks.contains { hunk in
            let lines = hunk.commentable(side)
            return lines.contains(end) && start.map { $0 < end && lines.contains($0) } != false
        }
    }
}

/// Output of `git diff` with the default `a/` and `b/` prefixes.
public struct UnifiedDiff: Equatable, Sendable {
    public var files: [FileDiff]

    public init(files: [FileDiff] = []) {
        self.files = files
    }

    public func file(_ path: String) -> FileDiff? {
        files.first { $0.path == path } ?? files.first { $0.oldPath == path }
    }

    public static func parse(_ data: Data) -> UnifiedDiff {
        var files: [FileDiff] = []
        var old = 0, new = 0, oldLeft = 0, newLeft = 0

        // Split on bytes: as characters, "\r\n" is a single one.
        for bytes in data.split(separator: 0x0a, omittingEmptySubsequences: false) {
            let line = String(decoding: bytes, as: UTF8.self)
            if oldLeft > 0 || newLeft > 0 {
                let text = String(decoding: bytes.dropFirst(), as: UTF8.self)
                var entry: DiffLine?
                switch bytes.first {
                case UInt8(ascii: "+"):
                    entry = DiffLine(kind: .added, new: new, text: text)
                    new += 1
                    newLeft -= 1
                case UInt8(ascii: "-"):
                    entry = DiffLine(kind: .removed, old: old, text: text)
                    old += 1
                    oldLeft -= 1
                case UInt8(ascii: " "), nil:
                    entry = DiffLine(kind: .context, old: old, new: new, text: text)
                    old += 1
                    new += 1
                    oldLeft -= 1
                    newLeft -= 1
                default:
                    break  // "\ No newline at end of file"
                }
                if let entry, !files.isEmpty, !files[files.count - 1].hunks.isEmpty {
                    files[files.count - 1].hunks[files[files.count - 1].hunks.count - 1].lines.append(entry)
                }
                continue
            }
            if line.hasPrefix("diff --git ") {
                let (a, b) = headerPaths(String(line.dropFirst("diff --git ".count)))
                files.append(FileDiff(oldPath: a, newPath: b))
                continue
            }
            guard !files.isEmpty else { continue }
            let index = files.count - 1
            if let hunk = hunkHeader(line) {
                files[index].hunks.append(hunk)
                (old, new, oldLeft, newLeft) = (hunk.oldStart, hunk.newStart, hunk.oldCount, hunk.newCount)
            } else if line.hasPrefix("new file mode") {
                files[index].oldPath = nil
            } else if line.hasPrefix("deleted file mode") {
                files[index].newPath = nil
            } else if line.hasPrefix("rename from ") || line.hasPrefix("copy from ") {
                files[index].oldPath = unquote(String(line.drop { $0 != " " }.dropFirst().drop { $0 != " " }.dropFirst()))
            } else if line.hasPrefix("rename to ") || line.hasPrefix("copy to ") {
                files[index].newPath = unquote(String(line.drop { $0 != " " }.dropFirst().drop { $0 != " " }.dropFirst()))
            } else if line.hasPrefix("--- ") {
                files[index].oldPath = sidePath(String(line.dropFirst(4)), prefix: "a/")
            } else if line.hasPrefix("+++ ") {
                files[index].newPath = sidePath(String(line.dropFirst(4)), prefix: "b/")
            } else if line.hasPrefix("Binary files ") || line.hasPrefix("GIT binary patch") {
                files[index].isBinary = true
            }
        }
        return UnifiedDiff(files: files)
    }

    private static func hunkHeader(_ line: String) -> DiffHunk? {
        guard let match = line.prefixMatch(of: /@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@/),
              let oldStart = Int(match.1), let newStart = Int(match.3)
        else { return nil }
        return DiffHunk(
            oldStart: oldStart, oldCount: match.2.flatMap { Int($0) } ?? 1,
            newStart: newStart, newCount: match.4.flatMap { Int($0) } ?? 1
        )
    }

    private static func sidePath(_ raw: String, prefix: String) -> String? {
        // git appends a tab to names containing spaces.
        let path = unquote(raw.hasSuffix("\t") ? String(raw.dropLast()) : raw)
        if path == "/dev/null" { return nil }
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
    }

    /// Only needed when nothing later names the file, as for binary and mode-only changes.
    private static func headerPaths(_ rest: String) -> (String?, String?) {
        if rest.hasPrefix("\"") || rest.hasSuffix("\"") {
            let parts = rest.matches(of: /"(?:\\.|[^"\\])*"|[^" ]+/).map { unquote(String($0.output)) }
            guard parts.count == 2 else { return (nil, nil) }
            return (String(parts[0].dropFirst(2)), String(parts[1].dropFirst(2)))
        }
        // "a/P b/P" splits in the middle, whatever spaces P holds. Renames are named on later lines.
        let length = (rest.count - 5) / 2
        if length > 0, rest.count == 2 * length + 5 {
            let first = String(rest.dropFirst(2).prefix(length))
            if rest.hasSuffix(" b/\(first)") { return (first, first) }
        }
        guard let split = rest.range(of: " b/") else { return (nil, nil) }
        return (String(rest[..<split.lowerBound].dropFirst(2)), String(rest[split.upperBound...]))
    }

    /// Undoes git's C-style quoting of unusual file names.
    static func unquote(_ path: String) -> String {
        guard path.count >= 2, path.hasPrefix("\""), path.hasSuffix("\"") else { return path }
        var bytes: [UInt8] = []
        var input = Array(path.utf8.dropFirst().dropLast())[...]
        while let byte = input.popFirst() {
            guard byte == UInt8(ascii: "\\"), let next = input.popFirst() else {
                bytes.append(byte)
                continue
            }
            switch next {
            case UInt8(ascii: "a"): bytes.append(7)
            case UInt8(ascii: "b"): bytes.append(8)
            case UInt8(ascii: "t"): bytes.append(9)
            case UInt8(ascii: "n"): bytes.append(10)
            case UInt8(ascii: "v"): bytes.append(11)
            case UInt8(ascii: "f"): bytes.append(12)
            case UInt8(ascii: "r"): bytes.append(13)
            case UInt8(ascii: "0")...UInt8(ascii: "7"):
                var value = Int(next - UInt8(ascii: "0"))
                for _ in 0..<2 {
                    guard let digit = input.first, (UInt8(ascii: "0")...UInt8(ascii: "7")).contains(digit) else { break }
                    value = value * 8 + Int(digit - UInt8(ascii: "0"))
                    input.removeFirst()
                }
                bytes.append(UInt8(truncatingIfNeeded: value))
            default: bytes.append(next)
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}
