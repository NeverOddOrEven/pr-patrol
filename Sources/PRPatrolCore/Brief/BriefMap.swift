import Foundation

/// One hunk of a diff, or a file the diff changes without any (a pure rename, a mode change, a binary file).
public struct DiffPart: Hashable, Sendable {
    /// The file's path as the diff names it.
    public var path: String
    /// The hunk's index in the file; nil for a file without hunks.
    public var hunk: Int?

    public init(path: String, hunk: Int?) {
        self.path = path
        self.hunk = hunk
    }
}

/// Places a brief's locations on the diff (SPEC §11, the Brief).
public enum BriefMap {
    /// A hunk shown whole is cut after this many lines.
    static let longestExcerpt = 400

    /// Every part of the diff, in its order.
    public static func parts(of diff: UnifiedDiff) -> [DiffPart] {
        diff.files.flatMap { file in
            file.hunks.isEmpty ? [DiffPart(path: file.path, hunk: nil)] : file.hunks.indices.map { DiffPart(path: file.path, hunk: $0) }
        }
    }

    /// The parts a location points at. Empty when it is outside the diff.
    public static func parts(of location: BriefLocation, in diff: UnifiedDiff) -> [DiffPart] {
        guard let file = diff.file(location.path) else { return [] }
        guard let range = range(of: location) else {
            return file.hunks.isEmpty ? [DiffPart(path: file.path, hunk: nil)] : file.hunks.indices.map { DiffPart(path: file.path, hunk: $0) }
        }
        return file.hunks.indices.filter { span(of: file.hunks[$0], side: location.side).overlaps(range) }
            .map { DiffPart(path: file.path, hunk: $0) }
    }

    /// The parts of the diff that no group of the map points at, in the diff's order, so an incomplete map can't hide code.
    public static func uncovered(by map: [BriefGroup], in diff: UnifiedDiff) -> [DiffPart] {
        let covered = Set(map.flatMap(\.locations).flatMap { parts(of: $0, in: diff) })
        return parts(of: diff).filter { !covered.contains($0) }
    }

    /// The diff around a location: each hunk it touches, cut to a few lines either side of its lines, which are marked.
    /// A location without lines shows each hunk of its file whole.
    public static func excerpts(for location: BriefLocation, in diff: UnifiedDiff) -> [HunkExcerpt] {
        guard let file = diff.file(location.path) else { return [] }
        return parts(of: location, in: diff).compactMap { part in
            guard let index = part.hunk else { return nil }
            let hunk = file.hunks[index]
            guard let range = range(of: location) else { return whole(hunk) }
            func number(_ line: DiffLine) -> Int? { location.side == .left ? line.old : line.new }
            let lines = hunk.lines
            let marked = lines.indices.filter { index in
                guard let value = number(lines[index]), range.contains(value) else { return false }
                return location.side == .left ? lines[index].kind != .added : lines[index].kind != .removed
            }
            guard let first = marked.first, let last = marked.last else { return whole(hunk) }
            let from = max(0, first - FindingContext.margin)
            let to = min(lines.count - 1, last + FindingContext.margin)
            return HunkExcerpt(
                header: header(hunk),
                rows: lines[from...to].enumerated().map { offset, line in row(line, quoted: marked.contains(from + offset)) },
                cutBefore: from > 0, cutAfter: to < lines.count - 1
            )
        }
    }

    /// One part of the diff, whole. Nil for a file without hunks: `note(for:)` says what changed.
    public static func excerpt(of part: DiffPart, in diff: UnifiedDiff) -> HunkExcerpt? {
        guard let index = part.hunk, let file = diff.file(part.path), file.hunks.indices.contains(index) else { return nil }
        return whole(file.hunks[index])
    }

    /// What a file without hunks changes.
    public static func note(for path: String, in diff: UnifiedDiff) -> String? {
        guard let file = diff.file(path) else { return nil }
        if file.isBinary { return "Binary file" }
        guard file.hunks.isEmpty else { return nil }
        if let old = file.oldPath, let new = file.newPath, old != new { return "Renamed from \(old), content unchanged" }
        if file.newPath == nil { return "Deleted" }
        if file.oldPath == nil { return "Added, empty" }
        return "Mode changed"
    }

    private static func range(of location: BriefLocation) -> ClosedRange<Int>? {
        guard let line = location.line else { return nil }
        let start = location.startLine ?? line
        return min(start, line)...max(start, line)
    }

    private static func span(of hunk: DiffHunk, side: DiffSide) -> Range<Int> {
        side == .left ? hunk.oldStart..<(hunk.oldStart + hunk.oldCount) : hunk.newStart..<(hunk.newStart + hunk.newCount)
    }

    private static func header(_ hunk: DiffHunk) -> String {
        "@@ -\(hunk.oldStart),\(hunk.oldCount) +\(hunk.newStart),\(hunk.newCount) @@"
    }

    private static func row(_ line: DiffLine, quoted: Bool) -> HunkExcerpt.Row {
        HunkExcerpt.Row(kind: line.kind, old: line.old, new: line.new, text: line.text, quoted: quoted)
    }

    private static func whole(_ hunk: DiffHunk) -> HunkExcerpt {
        let shown = hunk.lines.prefix(longestExcerpt)
        return HunkExcerpt(header: header(hunk), rows: shown.map { row($0, quoted: false) }, cutAfter: hunk.lines.count > shown.count)
    }
}
