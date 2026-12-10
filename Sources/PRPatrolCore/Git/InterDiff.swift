import Foundation

/// What changed in a pull request since the commit last reviewed, without the changes a rebase brought in (SPEC §7.2).
public enum InterDiff {
    /// A patch larger than this isn't written: the agent is told how to see it instead.
    static let patchLimit = 1_000_000

    /// Written as `context/since-review.json`, whether or not there is a patch.
    public struct Summary: Codable, Equatable, Sendable {
        public var reviewed: String
        public var head: String
        /// Whether the base moved under the pull request, so that the patch is the replayed change and not a plain diff.
        public var rebased: Bool
        /// Whether `since-review.patch` was written.
        public var patch: Bool
        /// Why there is no patch, or what to know about the one there is.
        public var note: String?
    }

    public struct Result: Equatable, Sendable {
        public var summary: Summary
        public var patch: Data?
    }

    /// The caller holds the repository's lock and has `head` and `base` in the mirror. Nothing here throws for a reason
    /// the agent can be told: a reviewed commit that is gone, a conflict and a patch too large come back as a note.
    public static func compute(git: GitRunner, mirror: URL, reviewed: String, head: String, base: String) async -> Result {
        let plain = "git diff \(reviewed) \(head)"
        func result(_ rebased: Bool, patch: Data? = nil, note: String?) -> Result {
            Result(summary: Summary(reviewed: reviewed, head: head, rebased: rebased, patch: patch != nil, note: note), patch: patch)
        }
        func text(_ arguments: [String]) async throws -> String { try await git.text(["--git-dir", mirror.path] + arguments) }

        for sha in [reviewed, head, base] where sha.wholeMatch(of: /[0-9a-f]{40,64}/) == nil {
            return result(false, note: "\(sha) isn't a commit id.")
        }
        guard (try? await text(["cat-file", "-e", "\(reviewed)^{commit}"])) != nil else {
            return result(false, note: "The commit last reviewed is no longer in the repository here, so what changed since can't be shown.")
        }
        guard let oldBase = try? await text(["merge-base", reviewed, base]), let newBase = try? await text(["merge-base", head, base]) else {
            return result(false, note: "The commit last reviewed and the head have no history in common with the base branch.")
        }
        let rebased = oldBase != newBase

        do {
            var from = reviewed
            var note: String?
            if rebased {
                // Replays the reviewed change onto the new base without a checkout. Exits 1 for conflicts.
                let merged = try await git.answer(
                    ["--git-dir", mirror.path, "merge-tree", "--write-tree", "-z", "--name-only", "--no-messages",
                     "--merge-base=\(oldBase)", newBase, reviewed],
                    answers: [0, 1]
                )
                guard merged.status == 0 else {
                    let files = BranchStatus.conflictedFiles(merged.output).prefix(5).joined(separator: ", ")
                    return result(true, note: "The base moved under the pull request, and the commit last reviewed doesn't replay onto it cleanly"
                        + (files.isEmpty ? "" : " (\(files))") + ". Run `\(plain)` in the worktree for the plain diff.")
                }
                guard let tree = String(decoding: merged.output, as: UTF8.self).split(separator: "\0").first.map(String.init),
                      tree.wholeMatch(of: /[0-9a-f]{40,64}/) != nil
                else {
                    return result(true, note: "The commit last reviewed couldn't be replayed onto the new base. Run `\(plain)` in the worktree for the plain diff.")
                }
                from = tree
                note = "The base moved under the pull request. This is the reviewed change replayed onto the new base and compared with the head, so it leaves out what the rebase brought in."
            }
            let patch = try await git.run(["--git-dir", mirror.path, "diff"] + DiffFingerprint.options + [from, head, "--"])
            guard patch.count <= patchLimit else {
                return result(rebased, note: "The change since the last review is too large to include. Run `\(plain)` in the worktree to see it.")
            }
            guard !patch.isEmpty else {
                return result(rebased, note: "No file differs from the commit last reviewed: the head is a rebase or a merge of it and nothing more.")
            }
            return result(rebased, patch: patch, note: note)
        } catch {
            return result(rebased, note: "The change since the last review couldn't be worked out here. Run `\(plain)` in the worktree to see it.")
        }
    }
}
