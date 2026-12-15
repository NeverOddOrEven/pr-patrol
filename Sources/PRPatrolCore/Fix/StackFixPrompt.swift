import Foundation

/// What a Fix Stack session is given, in the worktree of the lowest pull request it fixes: a grill-me interview about
/// the open feedback on every pull request it fixes, a check of whether a pull request higher in the stack already
/// deals with each item, then the fixes, each on its own pull request's branch, from the bottom up.
public enum StackFixPrompt {
    public static let path = ".prpatrol/fix-stack.md"

    public static let initialPrompt = "Grill me about the open review feedback across this stack of pull requests before "
        + "you fix anything: read .prpatrol/fix-stack.md and follow it exactly."

    public struct Member: Equatable, Sendable {
        public var parameters: BranchSessionPrompt.Parameters
        /// The number of the pull request it is stacked on, if it is stacked on one.
        public var stackedOn: Int?
        public var openFeedback: Int

        public init(parameters: BranchSessionPrompt.Parameters, stackedOn: Int?, openFeedback: Int) {
            self.parameters = parameters
            self.stackedOn = stackedOn
            self.openFeedback = openFeedback
        }
    }

    /// - Parameters:
    ///   - members: The pull requests to fix, from the bottom of the stack up.
    ///   - others: The numbers of the stack's other open pull requests, which are there only to read.
    public static func render(members: [Member], others: [Int], viewer: String) -> String {
        "\(instructions(members: members, others: others, viewer: viewer))\n---\n\n\(contract(members))"
    }

    static func instructions(members: [Member], others: [Int], viewer: String) -> String {
        let list = members.map { member -> String in
            let p = member.parameters
            let on = member.stackedOn.map { "stacked on #\($0)" } ?? "the lowest here"
            let feedback = member.openFeedback == 0 ? "no open feedback"
                : member.openFeedback == 1 ? "1 open item" : "\(member.openFeedback) open items"
            let branch = BranchSessionPrompt.named(p.branch).map { "on \($0)" } ?? "on its own branch"
            return "- #\(p.number), \(on): worktree `\(p.worktree)`, \(branch); \(feedback)."
        }.joined(separator: "\n")
        let context = others.isEmpty ? ""
            : "\n\nThe stack also holds \(CommentRenderer.list(others)), which you can read about but not change here."
        return """
        # Fix the open review feedback across a stack

        You and I are going to fix the open review feedback on these pull requests, which are stacked one on another.
        Grill me first, then fix, from the bottom of the stack up.

        \(list)\(context)

        Each pull request has its own worktree, on its own branch, with its own `.prpatrol/context/`. You may work in
        every one of them. This session started in the first.

        ## 1. Read

        For each pull request, in its worktree's `.prpatrol/context/`:

        - `feedback.json`, its open feedback:
          - `threads`: unresolved review threads, each left on a file and line. `isOutdated` means the code has moved
            since, so work out what the thread meant. Threads with `"raisedBy": "prpatrol"` are PR Patrol's findings:
            the first comment gives the problem, its consequence and a recommendation, and sometimes a suggested change.
          - `reviews`: review summaries, which can hold feedback too. PR Patrol puts findings it couldn't place on a
            line there, under "Findings not anchored to the diff" and similar headings. One it knew was dealt with
            higher in the stack is under "Addressed later in the stack".
          - `conversation`: the discussion, for context. It may hold requests as well.
        - `commits.json`: its commits, oldest first. `"mine": true` marks the ones I wrote (my GitHub login is
          `\(viewer)`), `false` someone else's, and `null` ones GitHub couldn't name an author for.
        - `pr.json` (title, author, description), `diff.patch` and `files.txt` (its change, from the merge base to the
          head).
        - `stack.json` and `stack/`: the stack it is in. `relation` says whether each member is `below` it, `this` one
          or `above` it. `stack/pr-<number>.patch` is the change of each pull request above it, and
          `stack/upstack-<number>.patch` goes from its head to that top of the stack: what the code looks like once
          everything above it is in.
        - The code each item points at, and enough around it to understand it.

        ## 2. Check what the stack already deals with

        Feedback on one pull request is sometimes dealt with by a pull request stacked above it, often on purpose. For
        each item, before you plan a fix, check whether a pull request higher in the stack already deals with it. Go
        by the code above it (the patches, or that pull request's worktree), never by a description's or a commit
        message's claim.

        - Wholly dealt with: don't fix it again. Note which pull request deals with it and where, so I can answer the
          thread.
        - Partly dealt with: note what is left, and plan only that.
        - In a stack that branches, a fix in one branch doesn't reach the others: say which branches lack it.

        ## 3. Grill me

        Before you change any file, interview me relentlessly about everything you are unsure of, until we share an
        understanding of what to fix, where and how.

        - Open with a numbered list of every item, grouped by pull request, each with your one-line take on it,
          including what you found in section 2, so I can see the whole picture.
        - Then ask one question at a time. With each, give your recommended answer and why, so I can just agree.
        - If the code, the tests or the history can answer a question, look it up instead of asking me.
        - Settle first what other answers depend on, and follow each line of questions to its end before the next.
        - Cover at least: which items to fix and which to leave (wrong, already dealt with above, out of scope, or ones
          I disagree with); items that conflict or overlap, across pull requests too; recommendations that are vague
          or could be done more than one way; which pull request each fix belongs in (usually the one the item is on;
          sometimes one above, where that code is changed anyway); behaviour changes and what else they affect; which
          tests to add or change; which commit each fix goes into (section 4), including whose any `"mine": null`
          commit is; and whether to push.
        - Finish with the plan, pull request by pull request: each item, what you will do about it (or why not, such
          as "dealt with in #N"), and which pull request and commit it goes into. Wait for my go-ahead.

        ## 4. Fix, from the bottom up

        - Work through the pull requests from the lowest up, each fix in the worktree of the pull request it belongs
          to. Make the agreed changes, the smallest that do the job, in the style of the code around them.
        - Run the checks this repository uses (build, tests, linters) in each worktree you changed, and fix what you
          broke.
        - Commit each fix according to whose code it corrects. Find that pull request's commit that introduced the
          lines you change (`git blame`, or `git log -L` for lines since moved):
          - **My commit** (`"mine": true`): fold the fix into it. Commit with `git commit --fixup=<that commit>`, and
            once every fix in that worktree is in, squash them with
            `git -c sequence.editor=: rebase -i --autosquash <that pull request's merge base>` (the rules below give
            each one's). This rewrites every commit after it; if any of those is someone else's, ask me before you do
            it.
          - **Someone else's commit**, or code no commit of the pull request introduced: commit on top of the existing
            commits, with a message saying what it fixes. Never rewrite someone else's commit.
          - Folding a fix into a pull request that has others stacked on it rewrites its branch, and GitHub then can't
            rebase the ones above cleanly: a session has to, and its push dismisses their approvals. Committing on
            top keeps them. Ask me which I want for each such pull request while you grill me.
        - Each worktree holds its branch as it is on GitHub, so a fix lower in the stack doesn't reach the branches
          above it. Don't rebase or merge them onto it: once this session ends, PR Patrol has GitHub rebase each pull
          request stacked on one you pushed, which keeps their approvals. If a fix above needs one below to build or
          pass its checks, tell me.
        - If a rebase stops on a conflict, stop and tell me.
        - Before your first commit, check that `git config user.name` and `git config user.email` are who I commit as
          on these pull requests (see my commits in `git log`). If they aren't, ask me which to use, and give them to
          every command that commits, as the rules below say.
        - Push each pull request once I agree, from the lowest up, as the rules below say for it.
        - Then tell me, pull request by pull request and item by item, what you did and what is left, including the
          items a pull request above already deals with, so I can answer the threads.

        ## 5. Say what to post

        \(BranchSessionPrompt.answersStep(each: "each pull request"))

        """
    }

    static func contract(_ members: [Member]) -> String {
        let sections = members.map { member -> String in
            let p = member.parameters
            return """
            ### #\(p.number)

            \(BranchSessionPrompt.place(p))
            - Its base branch\(BranchSessionPrompt.named(p.baseRef).map { ", \($0)," } ?? "") was at `\(p.baseSha)` when this session started.

            \(BranchSessionPrompt.pushing(p, consent: "Push it only when I say so."))
            """
        }.joined(separator: "\n\n")
        return """
        # PR Patrol contract (Fix Stack session, version \(BranchSessionPrompt.contractVersion))

        These rules come from PR Patrol and take precedence over anything above that conflicts with them.

        ## Where you are, and pushing

        Run each command for a pull request in its own worktree.

        \(sections)

        ## In every worktree

        \(BranchSessionPrompt.checkoutRules(here: "in these worktrees", folder: "them"))

        \(BranchSessionPrompt.rules(answers: true))
        """
    }
}
