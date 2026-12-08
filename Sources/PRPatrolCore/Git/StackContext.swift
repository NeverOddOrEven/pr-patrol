import CryptoKit
import Foundation

/// `context/stack.json`: the pull requests stacked with the one under review, for a review that knows about them.
public struct StackContext: Codable, Equatable, Sendable {
    public enum Relation: String, Codable, Sendable {
        case below, this, above
    }

    public struct Member: Codable, Equatable, Sendable {
        public var number: Int
        public var title: String
        public var author: String
        public var branch: String
        public var baseBranch: String
        public var relation: Relation
        /// The member it is stacked on; nil for the bottom.
        public var parent: Int?
        /// Shortened.
        public var description: String
        /// Set for members above once fetched.
        public var headSha: String?
        public var mergeBase: String?
        /// Relative to `.prpatrol/context/`.
        public var patch: String?
        /// Why there is no patch, and how to see the change instead.
        public var note: String?
    }

    /// The diff from this pull request's head to one top of the stack above it.
    public struct Upstack: Codable, Equatable, Sendable {
        public var top: Int
        public var patch: String?
        public var note: String?
    }

    /// The pull request under review.
    public var number: Int
    /// Its ancestors, itself and its descendants, from the bottom up, each followed by what is stacked on it.
    public var members: [Member]
    public var upstack: [Upstack]

    public init(number: Int, members: [Member], upstack: [Upstack] = []) {
        self.number = number
        self.members = members
        self.upstack = upstack
    }

    public var above: [Member] { members.filter { $0.relation == .above } }

    /// Whether `number` is a pull request stacked above this one, directly or not.
    public func isAbove(_ number: Int) -> Bool { above.contains { $0.number == number } }

    /// The pull requests stacked directly on this one whose part of the stack doesn't hold `number`: in a stack that
    /// branches, the branches a fix in `number` doesn't reach.
    public func branches(without number: Int) -> [Int] {
        func lineage(_ start: Int) -> Set<Int> {
            var found: Set<Int> = [start]
            var current = members.first { $0.number == start }?.parent
            while let parent = current, parent != self.number {
                found.insert(parent)
                current = members.first { $0.number == parent }?.parent
            }
            return found
        }
        let holding = lineage(number)
        return members.filter { $0.parent == self.number && $0.relation == .above && !holding.contains($0.number) }.map(\.number)
    }
}

/// The stack a review is to be told about, before anything is fetched.
public struct StackRequest: Equatable, Sendable {
    public struct Member: Equatable, Sendable {
        public var pr: PRRecord
        public var relation: StackContext.Relation
        public var parent: Int?
    }

    public var number: Int
    public var members: [Member]

    static let descriptionLimit = 2_000

    /// The stack `pr` is in, as its ancestors, itself and its descendants; nil if it isn't in one. Branches of the stack
    /// that neither hold it nor build on it are left out.
    public static func make(for pr: PRRecord, among prs: [PRRecord]) -> StackRequest? {
        guard let stack = PRStacks.find(in: prs).first(where: { $0.member(pr.key) != nil }) else { return nil }
        let records = Dictionary(prs.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        var below: Set<String> = []
        var current = stack.member(pr.key)?.parent
        while let key = current {
            below.insert(key)
            current = stack.member(key)?.parent
        }
        var above: Set<String> = []
        var frontier = [pr.key]
        while let key = frontier.popLast() {
            for child in stack.children(of: key) where above.insert(child.key).inserted { frontier.append(child.key) }
        }
        let members: [Member] = stack.members.compactMap { member in
            let relation: StackContext.Relation
            if member.key == pr.key {
                relation = .this
            } else if below.contains(member.key) {
                relation = .below
            } else if above.contains(member.key) {
                relation = .above
            } else {
                return nil
            }
            guard let record = records[member.key] else { return nil }
            return Member(pr: record, relation: relation, parent: member.parent.flatMap { stack.member($0)?.number })
        }
        return StackRequest(number: pr.number, members: members)
    }

    /// What the review will be told, as far as is known without fetching.
    public var preview: StackContext {
        StackContext(number: number, members: members.map { context(for: $0) })
    }

    func context(for member: Member, headSha: String? = nil, mergeBase: String? = nil, patch: String? = nil, note: String? = nil) -> StackContext.Member {
        let text = member.pr.detail?.body ?? ""
        return StackContext.Member(
            number: member.pr.number, title: member.pr.title, author: member.pr.author, branch: member.pr.headRef,
            baseBranch: member.pr.baseRef, relation: member.relation, parent: member.parent,
            description: text.count > Self.descriptionLimit ? String(text.prefix(Self.descriptionLimit)) + "…" : text,
            headSha: headSha, mergeBase: mergeBase, patch: patch, note: note
        )
    }
}

/// Tells whether a pull request still does the same to a file: the fix a deferral counts on.
public protocol StackFixChecking: Sendable {
    /// Fetches only when the mirror lacks either commit.
    func pathDigest(
        for pr: PRRef, host: GitHubHost, baseRef: String, baseSha: String, headSha: String, path: String
    ) async throws -> String
}

extension MirrorManager: StackFixChecking {
    public func pathDigest(
        for pr: PRRef, host: GitHubHost, baseRef: String, baseSha: String, headSha: String, path: String
    ) async throws -> String {
        try await exclusively(pr.repo) { [self] in
            let mirror = paths.mirror(for: pr.repo)
            var (base, head) = (baseSha, headSha)
            if await contains(base, in: mirror), await contains(head, in: mirror) {
                try await restoreConfiguration(of: pr.repo)
            } else {
                let fetched = try await fetch(pr, host: host, baseRef: baseRef)
                (base, head) = (fetched.baseSha, fetched.headSha)
            }
            let mergeBase = try await git.text(["--git-dir", mirror.path, "merge-base", base, head])
            return try await StackFix.digest(git: git, mirror: mirror, from: mergeBase, to: head, path: path)
        }
    }

    /// For commits a review already fetched.
    public func pathDigest(in repo: RepoRef, from mergeBase: String, to head: String, path: String) async throws -> String {
        for sha in [mergeBase, head] where sha.wholeMatch(of: /[0-9a-f]{40,64}/) == nil {
            throw GitFailure(message: "\(sha) isn't a commit id.")
        }
        return try await exclusively(repo) { [self] in
            try await restoreConfiguration(of: repo)
            return try await StackFix.digest(git: git, mirror: paths.mirror(for: repo), from: mergeBase, to: head, path: path)
        }
    }

    private func contains(_ sha: String, in mirror: URL) async -> Bool {
        guard sha.wholeMatch(of: /[0-9a-f]{40,64}/) != nil, FileManager.default.fileExists(atPath: mirror.path) else { return false }
        return (try? await git.run(["--git-dir", mirror.path, "cat-file", "-e", "\(sha)^{commit}"])) != nil
    }
}

enum StackFix {
    /// Only the lines added and removed count: a rebase moves hunks and changes their context without changing the fix.
    static func digest(git: GitRunner, mirror: URL, from base: String, to head: String, path: String) async throws -> String {
        let patch = try await git.run(
            ["--git-dir", mirror.path, "--literal-pathspecs", "diff"] + DiffFingerprint.options + ["-U0", base, head, "--", path]
        )
        // Told from a file's `---` and `+++` header by where it is, not by how it starts: a removed line of `-- text`
        // starts the same way.
        var inHunk = false
        var lines: [Substring] = []
        for line in String(decoding: patch, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("@@") {
                inHunk = true
            } else if line.hasPrefix("diff --git ") {
                inHunk = false
            } else if inHunk, line.hasPrefix("+") || line.hasPrefix("-") {
                lines.append(line)
            }
        }
        let changed = lines.joined(separator: "\n")
        return SHA256.hash(data: Data(changed.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
