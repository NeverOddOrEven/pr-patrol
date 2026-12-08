import Foundation

/// `context/commits.json`: the pull request's commits, oldest first, for the claims their messages make (SPEC §6).
/// Read from the mirror rather than from GitHub, whose list stops at 250 commits.
public struct CommitsContext: Codable, Equatable, Sendable {
    public struct Commit: Codable, Equatable, Sendable {
        public var id: String
        public var author: String
        /// ISO 8601, as the commit records it.
        public var date: String
        public var message: String

        public init(id: String, author: String, date: String, message: String) {
            self.id = id
            self.author = author
            self.date = date
            self.message = message
        }
    }

    public var commits: [Commit]
    /// What was left out or cut short, if anything.
    public var note: String?

    public static let commitLimit = 500
    public static let messageLimit = 4096

    public init(commits: [Commit], note: String? = nil) {
        self.commits = commits
        self.note = note
    }

    static func read(git: GitRunner, gitDirectory: URL, from base: String, to head: String) async -> CommitsContext {
        do {
            let range = "\(base)..\(head)"
            let total = Int(try await git.text(["--git-dir", gitDirectory.path, "rev-list", "--count", range])) ?? 0
            let log = try await git.run([
                "--git-dir", gitDirectory.path, "log", "-z", "--format=%H%x00%an%x00%aI%x00%B",
                "--max-count=\(commitLimit)", range, "--",
            ])
            return make(log: log, total: total)
        } catch {
            return CommitsContext(commits: [], note: "The commits couldn't be read here. Run `git log \(base)..\(head)` in the worktree to see them.")
        }
    }

    /// From `git log -z` with the fields above, newest first.
    static func make(log: Data, total: Int) -> CommitsContext {
        var fields = log.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        if fields.last?.isEmpty == true { fields.removeLast() }
        var commits: [Commit] = []
        var cut = 0
        for start in stride(from: 0, to: fields.count - 3, by: 4) {
            var message = fields[start + 3].trimmingCharacters(in: .newlines)
            if message.utf8.count > messageLimit {
                message = prefix(message, bytes: messageLimit) + "\n[cut]"
                cut += 1
            }
            commits.append(Commit(id: fields[start], author: fields[start + 1], date: fields[start + 2], message: message))
        }
        commits.reverse()
        var notes: [String] = []
        if total > commits.count {
            notes.append("The pull request has \(total) commits; only the newest \(commits.count) are listed.")
        }
        if cut > 0 {
            notes.append("\(cut == 1 ? "One message was" : "\(cut) messages were") cut to \(messageLimit) bytes, marked [cut].")
        }
        return CommitsContext(commits: commits, note: notes.isEmpty ? nil : notes.joined(separator: " "))
    }

    private static func prefix(_ text: String, bytes limit: Int) -> String {
        var result = ""
        var used = 0
        for character in text {
            let size = character.utf8.count
            guard used + size <= limit else { break }
            result.append(character)
            used += size
        }
        return result
    }
}
