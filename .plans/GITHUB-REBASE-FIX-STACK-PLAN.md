# PR Patrol — Rebase through GitHub, Review Stack choices, Fix Stack

Status: **done (2026-12-07), merged into `main` locally and not pushed.** The GitHub mutation is tested against a
mock only; the sheets and buttons are compiled, not driven by hand.

## The asks (2026-12-07)

1. "The rebase should go through the GitHub CLI/API so that approvals are not dismissed. If the rebase fails, only then
   should an interactive AI session run to resolve the merge conflicts before pushing the rebased PR."
2. "When reviewing a stack, PRs that have already been approved should be excluded. However, I want the ability to
   manually toggle individual PRs on/off. All unapproved PRs should be selected by default, Approved PRs deselected by
   default."
3. "I also want the ability to Fix a stack." Then: "'Fixing a stack' means addressing all the feedback posted to any PR
   in the stack. Similar to how the 'Review Stack...' works now, the 'Fix Stack...' should be aware that there are other
   PRs that may address the feedback posted on any given PR."

Owner's decisions (2026-12-07, asked):
- **Stacked pull requests above a rebased one:** GitHub first for each, so its approvals stay. If GitHub refuses, a
  rebase session rebases it with `git rebase --onto <new head below> <old head below>`. Afterwards PR Patrol compares
  each one's change and commit count with what they were and warns when GitHub's rebase changed either.
- **Fix Stack:** one interactive session for the whole stack, with a checklist (members with open feedback checked by
  default). It grills once about the feedback on every checked member, then fixes each on its own branch from the
  bottom up and pushes each. The pull requests above a fixed one are then brought up to date as Rebase does it.

## Design

### Rebase through GitHub
- GraphQL `updatePullRequestBranch(input: {pullRequestId, expectedHeadOid, updateMethod: REBASE})`, GitHub's own
  "Update with rebase", made with the host's token, with the head as just fetched as the lease. The pull request's node
  id comes from a query first. GitHub may answer before the branch has moved, so the head is read again a few times.
- Before asking GitHub: the mirror is fetched; nothing to rebase is refused as before; a branch worktree holding work
  that isn't on GitHub still goes to a session (a rebase there would leave that work on commits GitHub no longer has).
- GitHub refusing the rebase itself (a conflict, mostly) opens the rebase session, saying what GitHub said. Not being
  allowed, not found, rate limits, sign-in and network failures are errors: nothing opens.
- The local git rebase and push (`DirectRebase`) go, and with them reading the user's git identity. PR Patrol again
  never rebases or pushes with git itself; the source test goes back to allowing neither.
- A branch worktree that holds nothing is removed after, as before.

### The stack above
- `rebaseAbove` goes through GitHub for each child, parent first. Already built on the new head: left alone.
- After GitHub's rebase of a child: its change (diff fingerprint from the head below to its head) and its commit count
  are compared with before (old head below to its old head). A difference is reported in the notice.
- GitHub refuses a child: a rebase session opens for it with `--onto <new> <old>` in its prompt. Everything above it is
  left until that session pushes.
- When a rebase session ends having moved the branch, the pull requests stacked on it are rebased the same way.

### Review Stack choices
- The sheet lists every open, eligible member with a toggle: unapproved on, approved (`Approval.mark`) off and marked
  Approved. Ineligible and closed members stay listed as not reviewed, with why.

### Fix Stack
- **Where offered:** beside Review Stack (Overview's stack section, a stack member's row menu).
- **Sheet:** every open member with a toggle; on when it has open feedback, off when it has none known, but still
  selectable, for a fix that belongs in it. Approved members aren't treated differently.
- **Session:** `SessionKind.fixStack`, interactive, one per stack. It holds every checked member's one session. Each
  checked member gets its own branch worktree (as Fix Feedback prepares it, with its feedback and commits) plus the
  stack context a review gets (`stack.json`, patches of the members above). The session runs in the lowest checked
  member's worktree, with the others added as directories the agent may work in, and its terminal is shown there.
- **Prompt (`.prpatrol/fix-stack.md`):** read every checked member's feedback; for each item, check in the code above it
  whether a pull request higher in the stack already deals with it, and if so say so instead of fixing it again; grill
  once across the stack; fix bottom-up, each fix in its own pull request's worktree, committed as Fix Feedback commits;
  don't rebase the branches above onto the fixes (PR Patrol does it through GitHub once the session ends); for a
  member with others stacked on it, ask whether to fold fixes in (GitHub then can't rebase the ones above cleanly) or
  commit on top; push each once agreed, with that member's own commands. The contract lists every member's worktree, branch, head and push
  commands.
- **After:** when the session ends, PR Patrol reads each member's head; for each one that moved, the pull requests
  stacked on it are rebased as Rebase does it, relative to the heads they were built on when the session started.

## Phases
1. Plan.
2. Rebase through GitHub, for one pull request and for the stack above; rebase sessions with `--onto`; rebasing above
   after a rebase session.
3. Review Stack choices.
4. Fix Stack: core (session kind, multi-member hold, worktrees, prompt, after-session rebase), then the interface.
5. README, spec, full test run and build.
