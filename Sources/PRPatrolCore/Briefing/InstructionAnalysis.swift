import Foundation

/// What a PR does to the files an agent is told to follow, worked out from the repository's trees.
/// Saved with a run as `instructions.json`, and shown before one as the review briefing.
public struct InstructionAnalysis: Codable, Equatable, Sendable {
    public enum Change: String, Codable, Sendable {
        case added, modified, deleted
    }

    /// A PR's change to a file that configures an agent.
    public struct ConfigChange: Codable, Equatable, Sendable {
        public var path: String
        public var change: Change
        /// Instruction files come from the base branch; anything else is removed.
        public var isInstructions: Bool
        /// Whether the base branch has the file, so that its version is what the worktree gets.
        public var inBase: Bool
    }

    public enum ImportTarget: String, Codable, Sendable {
        /// Another instruction file that is kept: its base-branch version is used.
        case keptInstruction
        /// An ordinary file, which is the PR's version in the worktree.
        case ordinaryFile
        /// A kind of agent configuration, which is removed from the worktree.
        case removedConfiguration
        /// An absolute or home-relative path, or one that climbs out of the repository.
        case outsideRepository
        /// A file the worktree doesn't have: the PR deleted it, or only the PR's removal reached it.
        case notInWorktree
    }

    /// An import line in an instruction file that is kept.
    public struct Import: Codable, Equatable, Sendable {
        public var file: String
        public var target: String
        public var resolved: String?
        public var kind: ImportTarget
        /// For an ordinary file: whether the PR changes it, which lets the PR write what the agent reads.
        public var changedByPR: Bool
        public var isLink: Bool
        /// The agents documented to expand imports in this file. Empty doesn't mean they don't.
        public var agents: [AgentKind]
    }

    public var headSha: String
    public var baseSha: String
    public var mergeBase: String
    public var files: AgentConfigSanitizer.Report
    public var changes: [ConfigChange]
    public var imports: [Import]
    /// Whether the changed files were too many to look through, in which case `imports` may undercount.
    public var truncated: Bool

    /// The PR's own copy of an instruction file is never used; this is the part of it that matters.
    public var changedInstructions: [ConfigChange] { changes.filter(\.isInstructions) }
    public var removedConfiguration: [ConfigChange] { changes.filter { !$0.isInstructions } }
    public var riskyImports: [Import] { imports.filter { $0.kind == .ordinaryFile && $0.changedByPR || $0.kind == .outsideRepository } }
}

/// Finds import lines such as `@docs/style.md` in an instruction file.
public enum ImportScanner {
    /// The paths named by imports, as written, skipping code spans and fenced code.
    public static func targets(in text: String) -> [String] {
        var found: [String] = []
        var fence: Substring?
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.drop { $0 == " " }
            if let opened = fence {
                if line.hasPrefix(opened) { fence = nil }
                continue
            }
            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                fence = line.prefix(3)
                continue
            }
            found += tokens(in: withoutCodeSpans(String(rawLine)))
        }
        return found
    }

    private static func withoutCodeSpans(_ line: String) -> String {
        var result = ""
        var inSpan = false
        for character in line {
            if character == "`" {
                inSpan.toggle()
                result.append(" ")
            } else {
                result.append(inSpan ? " " : character)
            }
        }
        return result
    }

    private static func tokens(in line: String) -> [String] {
        var found: [String] = []
        var index = line.startIndex
        var previous: Character? = nil
        while index < line.endIndex {
            let character = line[index]
            if character == "@", previous == nil || previous == " " || previous == "\t" || previous == "(" {
                var token = ""
                var next = line.index(after: index)
                while next < line.endIndex {
                    let following = line[next]
                    if following == "\\", line.index(after: next) < line.endIndex, line[line.index(after: next)] == " " {
                        token.append(" ")
                        next = line.index(next, offsetBy: 2)
                        continue
                    }
                    if following.isWhitespace { break }
                    token.append(following)
                    next = line.index(after: next)
                }
                while let last = token.last, ".,;:)]}\"'".contains(last) { token.removeLast() }
                if !token.isEmpty { found.append(token) }
                previous = line[line.index(before: next)]
                index = next
                continue
            }
            previous = character
            index = line.index(after: index)
        }
        return found
    }
}

extension InstructionAnalysis {
    /// Files read through before giving up, so that a huge PR can't make this slow.
    static let changedFileLimit = 20_000

    /// Works out the analysis for a PR, from a mirror.
    /// - Parameter report: What the sanitizer already did, when it has just run, so it isn't worked out twice.
    public static func analyze(
        git: GitRunner, gitDirectory: URL, headSha: String, baseSha: String, mergeBase: String,
        report: AgentConfigSanitizer.Report? = nil, excluding exclusions: AgentConfigSanitizer.Exclusions = .none
    ) async throws -> InstructionAnalysis {
        let head = try await AgentConfigSanitizer.tree(headSha, git: git, gitDirectory: gitDirectory)
        let base = try await AgentConfigSanitizer.tree(baseSha, git: git, gitDirectory: gitDirectory)
        let files: AgentConfigSanitizer.Report
        if let report {
            files = report
        } else {
            files = try await AgentConfigSanitizer.plan(head: head, base: base, excluding: exclusions) { entry in
                try await git.run(["--git-dir", gitDirectory.path, "cat-file", "blob", entry.object])
            }.report
        }

        let raw = try await git.run([
            "--git-dir", gitDirectory.path, "diff", "--no-ext-diff", "--no-textconv", "--no-color", "--no-renames",
            "--raw", "--no-abbrev", "-z", mergeBase, headSha, "--",
        ])
        let basePaths = Set(base.map(\.path))
        var changes: [ConfigChange] = []
        var changedPaths: Set<String> = []
        var truncated = false
        var fields = String(decoding: raw, as: UTF8.self).split(separator: "\0", omittingEmptySubsequences: true).map(String.init)[...]
        while let header = fields.popFirst() {
            let parts = header.dropFirst().split(separator: " ").map(String.init)
            guard header.hasPrefix(":"), parts.count == 5, let path = fields.popFirst() else { continue }
            if changedPaths.count >= changedFileLimit {
                truncated = true
                continue
            }
            changedPaths.insert(path)
            let status = parts[4].prefix(1)
            let symlink = parts[0] == "120000" || parts[1] == "120000"
            guard let kind = AgentConfigSanitizer.classify(path, isSymlink: symlink) else { continue }
            let change: Change = status == "A" ? .added : status == "D" ? .deleted : .modified
            changes.append(ConfigChange(
                path: path, change: change, isInstructions: kind == .instructions, inBase: basePaths.contains(path)
            ))
        }
        changes.sort { $0.path < $1.path }

        let imports = try await imports(
            files: files, head: head, base: base, changedPaths: changedPaths, git: git, gitDirectory: gitDirectory
        )
        return InstructionAnalysis(
            headSha: headSha, baseSha: baseSha, mergeBase: mergeBase, files: files, changes: changes,
            imports: imports, truncated: truncated
        )
    }

    private static func imports(
        files: AgentConfigSanitizer.Report, head: [AgentConfigSanitizer.Entry], base: [AgentConfigSanitizer.Entry],
        changedPaths: Set<String>, git: GitRunner, gitDirectory: URL
    ) async throws -> [Import] {
        let headByPath = Dictionary(head.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let kept = Set(files.inherited.filter(\.isLoaded).map(\.path))
        var found: [Import] = []
        for file in files.inherited where file.isLoaded {
            let data = try await git.run(["--git-dir", gitDirectory.path, "cat-file", "blob", file.blob])
            let text = String(decoding: data, as: UTF8.self)
            for target in Set(ImportScanner.targets(in: text)).sorted() {
                guard let item = resolve(
                    target, from: file.path, kept: kept, headByPath: headByPath, basePaths: Set(base.map(\.path)),
                    changedPaths: changedPaths
                ) else { continue }
                found.append(Import(
                    file: file.path, target: target, resolved: item.path, kind: item.kind,
                    changedByPR: item.changed, isLink: item.isLink, agents: importers(of: file.path)
                ))
            }
        }
        return found
    }

    private static func importers(of path: String) -> [AgentKind] {
        let folded = path.folding(options: .caseInsensitive, locale: nil)
        return AgentKind.allCases.filter { agent in
            guard let imports = AgentInstructionFiles.sources(for: agent).imports else { return false }
            guard let allowed = imports.inFiles else { return true }
            return allowed.contains { name in
                let name = name.folding(options: .caseInsensitive, locale: nil)
                return folded == name || folded.hasSuffix("/" + name)
            }
        }
    }

    /// Where an import leads. Works on names only: nothing here opens a path built from a PR's text.
    static func resolve(
        _ target: String, from file: String, kept: Set<String>, headByPath: [String: AgentConfigSanitizer.Entry],
        basePaths: Set<String>, changedPaths: Set<String>
    ) -> (path: String?, kind: ImportTarget, changed: Bool, isLink: Bool)? {
        if target.hasPrefix("/") || target.hasPrefix("~") { return (nil, .outsideRepository, false, false) }
        var parts = file.split(separator: "/").map(String.init).dropLast()
        for part in target.split(separator: "/").map(String.init) {
            if part == ".." {
                guard parts.popLast() != nil else { return (nil, .outsideRepository, false, false) }
            } else if part != "." {
                parts.append(part)
            }
        }
        let path = parts.joined(separator: "/")
        guard !path.isEmpty else { return nil }
        let entry = headByPath[path]
        switch AgentConfigSanitizer.classify(path, isSymlink: entry?.isSymlink == true) {
        case .instructions:
            return kept.contains(path) ? (path, .keptInstruction, false, false) : (path, .notInWorktree, false, false)
        case .other:
            return (path, .removedConfiguration, false, false)
        case nil:
            if let entry { return (path, .ordinaryFile, changedPaths.contains(path), entry.isSymlink) }
            return basePaths.contains(path) ? (path, .notInWorktree, false, false) : nil
        }
    }
}
