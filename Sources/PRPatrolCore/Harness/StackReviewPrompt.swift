/// What a Review Stack session is given: `.prpatrol/stack-review.md` in the lowest chosen member's worktree. It sends the
/// agent through each member's own `prompt.md`, from the bottom of the stack up, each in that member's worktree (SPEC
/// §7.4). The members' prompts and contracts are a single review's, unchanged.
public enum StackReviewPrompt {
    /// Bumped whenever the text changes.
    public static let version = 1

    public static let path = "\(WorktreeManager.scratch)/stack-review.md"

    /// What the session is told when it starts.
    public static let initialPrompt = "Read .prpatrol/stack-review.md and follow it exactly."

    public struct Member: Equatable, Sendable {
        public var number: Int
        public var worktree: String
        /// Whether its review writes a Change Brief.
        public var brief: Bool

        public init(number: Int, worktree: String, brief: Bool) {
            self.number = number
            self.worktree = worktree
            self.brief = brief
        }
    }

    /// Titles and descriptions are the pull requests' own text, so only numbers and paths are given here: the members'
    /// prompts carry the rest, with the rules for treating it as data.
    /// - Parameters:
    ///   - members: From the bottom of the stack up.
    ///   - others: The stack's other members, which aren't reviewed in this session.
    public static func render(repository: String, members: [Member], others: [Int]) -> String {
        let list = members.enumerated().map { index, member in
            let files = member.brief ? "`findings.json` and `brief.json`" : "`findings.json`"
            return "\(index + 1). #\(member.number): worktree `\(member.worktree)`. Its instructions are "
                + "`\(member.worktree)/.prpatrol/prompt.md`, and it writes \(files) in `\(member.worktree)/.prpatrol/`."
        }.joined(separator: "\n")
        let skipped = others.isEmpty
            ? ""
            : "\nAlso in the stack, and not reviewed in this session: \(others.map { "#\($0)" }.joined(separator: ", ")). "
                + "Each pull request's instructions still tell you about them.\n"
        return """
            # Review a stack of pull requests (PR Patrol stack review, version \(version))

            I clicked Review Stack. Review these pull requests of `\(repository)` in this one session, one at a time,
            from the bottom of the stack up. Each has its own worktree, checked out at its own head, its own
            instructions and its own findings file.

            \(list)
            \(skipped)
            ## How

            - For each pull request in turn, read its `prompt.md` and follow it for that pull request alone. A path in
              it that starts with `.prpatrol/` is in that pull request's worktree, and so is its code: run commands
              there (`cd` into it, or `git -C`), not in this one, unless this one is that pull request's.
            - Where its instructions say to wait for me or to settle the findings with me, do so. Then write that pull
              request's findings file, tell me it is written, and only then start the next.
            - A finding goes in the findings file of the pull request whose own change it is about. Never write one
              pull request's findings or brief into another's folder.
            - If I tell you to skip a pull request, move on without writing its files.

            """
    }
}
