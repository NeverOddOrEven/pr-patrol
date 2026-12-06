import Foundation

/// Stops a PR from configuring the agent that reviews it (SPEC §6). Instruction and rule files
/// come from the base branch; every other kind of repository agent configuration is removed,
/// because hooks, servers, settings, skills, and commands can all run code from the worktree.
public enum AgentConfigSanitizer {
    public enum Kind: Equatable, Sendable {
        case instructions, other
    }

    /// Nil if the path has nothing to do with agent configuration.
    public static func classify(_ path: String, isSymlink: Bool = false) -> Kind? {
        // The default APFS volume ignores normalization and applies full case folding, so that
        // `.curſor` opens `.cursor`. `lowercased()` doesn't fold such characters.
        let parts = path.folding(options: .caseInsensitive, locale: nil).precomposedStringWithCanonicalMapping
            .split(separator: "/").map(String.init)
        for (index, part) in parts.enumerated() {
            let rest = Array(parts[(index + 1)...])
            switch part {
            case ".claude":
                if rest == ["claude.md"] || (rest.first == "rules" && rest.count > 1) { return .instructions }
                return .other
            case ".cursor":
                return rest.first == "rules" && rest.count > 1 ? .instructions : .other
            case ".grok":
                // Grok Build, which the Cursor CLI has become, reads rules from here and config of every other kind.
                return rest.first == "rules" && rest.count > 1 ? .instructions : .other
            case ".copilot", ".agents", ".codex", ".claude-plugin", ".grok-plugin":
                return .other
            case ".github":
                if rest == ["copilot-instructions.md"] || (rest.first == "instructions" && rest.count > 1) {
                    return .instructions
                }
                if let next = rest.first,
                   ["hooks", "agents", "skills", "prompts", "copilot", "chatmodes", "extensions", "mcp.json", "lsp.json"].contains(next) {
                    return .other
                }
                // A linked parent folder could smuggle any of the above in under another name.
                if rest.isEmpty, isSymlink { return .other }
            case ".vscode":
                if rest == ["mcp.json"] || (rest.isEmpty && isSymlink) { return .other }
            default:
                break
            }
        }
        // GitHub's own blog says Copilot reads a language-server file from the repository root as well as
        // from `.github/`. Elsewhere in the tree such a file is ordinary content.
        if parts == ["lsp.json"] { return .other }
        switch parts.last {
        case "claude.md", "agents.md", "agent.md", "gemini.md", ".cursorrules": return .instructions
        case "claude.local.md", ".mcp.json": return .other
        default: return nil
        }
    }

    struct Entry: Equatable {
        var mode: String
        var object: String
        var path: String
        var isSymlink: Bool { mode == "120000" }
        var isBlob: Bool { mode != "160000" }
    }

    static func tree(_ revision: String, git: GitRunner, gitDirectory: URL) async throws -> [Entry] {
        let output = try await git.run(["--git-dir", gitDirectory.path, "ls-tree", "-r", "-z", "--full-tree", revision])
        return String(decoding: output, as: UTF8.self).split(separator: "\0").compactMap { line in
            guard let tab = line.firstIndex(of: "\t") else { return nil }
            let fields = line[..<tab].split(separator: " ").map(String.init)
            guard fields.count == 3 else { return nil }
            return Entry(mode: fields[0], object: fields[2], path: String(line[line.index(after: tab)...]))
        }
    }

    /// Where a symlink in a tree leads, if it stays inside the tree and ends at a file.
    static func resolve(_ entry: Entry, in entries: [String: Entry], read: (Entry) async throws -> Data) async throws -> Entry? {
        var current = entry
        for _ in 0..<5 {
            guard current.isSymlink else { return current.isBlob ? current : nil }
            let target = String(decoding: try await read(current), as: UTF8.self)
            guard !target.hasPrefix("/") else { return nil }
            var parts = current.path.split(separator: "/").map(String.init).dropLast()
            for part in target.split(separator: "/").map(String.init) {
                if part == ".." {
                    guard parts.popLast() != nil else { return nil }
                } else if part != "." {
                    parts.append(part)
                }
            }
            guard let next = entries[parts.joined(separator: "/")] else { return nil }
            current = next
        }
        return nil
    }

    private static let sizeLimit = 2_000_000

    public static func apply(
        git: GitRunner, gitDirectory: URL, worktree: URL, headSha: String, baseSha: String
    ) async throws {
        let head = try await tree(headSha, git: git, gitDirectory: gitDirectory)
        let base = try await tree(baseSha, git: git, gitDirectory: gitDirectory)
        let baseByPath = Dictionary(base.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let headPaths = Set(head.map(\.path))
        let directory = SafeDirectory(worktree)
        var altered: Set<String> = []

        for entry in head where classify(entry.path, isSymlink: entry.isSymlink) != nil {
            try directory.remove(entry.path)
            altered.insert(entry.path)
        }

        func blob(_ entry: Entry) async throws -> Data {
            try await git.run(["--git-dir", gitDirectory.path, "cat-file", "blob", entry.object])
        }
        for entry in base where classify(entry.path, isSymlink: entry.isSymlink) == .instructions && entry.isBlob {
            guard let source = try await resolve(entry, in: baseByPath, read: blob) else { continue }
            let data = try await blob(source)
            guard data.count <= sizeLimit else { continue }
            // A PR file standing where a folder is needed gets replaced, so it counts as altered.
            var prefix = ""
            for part in entry.path.split(separator: "/").dropLast() {
                prefix += prefix.isEmpty ? String(part) : "/\(part)"
                if headPaths.contains(prefix) { altered.insert(prefix) }
            }
            try directory.write(data, to: entry.path)
            if headPaths.contains(entry.path) { altered.insert(entry.path) }
        }

        // Keeps the replacements from showing up as changes in the worktree.
        if !altered.isEmpty {
            let list = Data(altered.sorted().map { $0 + "\0" }.joined().utf8)
            _ = try await git.run(["update-index", "--skip-worktree", "-z", "--stdin"], in: worktree, input: list)
        }
    }
}
