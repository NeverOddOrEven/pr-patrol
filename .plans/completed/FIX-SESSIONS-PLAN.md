# PR Patrol — Fix sessions

Status: **built 2026-12-07, tests 386 → 404 (74 → 77 suites), then 417 (79 suites) with round 2, all passing;
compiled and tested only, not run in the app.** Committed on `improvements` as three local commits (the earlier
permissions and profile-name work, fix sessions, round 2), not pushed.

## The ask

"A way to launch into a session to fix all posted review findings. The session should open with a 'Grill me' prompt for
the AI to resolve any ambiguity or uncertainty needed to fix the posted issues."

Owner's decisions (2026-12-07):
- **Where:** a separate fix worktree, kept apart from the review worktree, which reviews, run deletion and the janitor
  leave alone. It goes when the user discards it, or once it is settled (nothing uncommitted, nothing unpushed) and the
  PR has closed or "Clean up worktrees now" runs.
- **Git:** the agent commits and pushes. The fix session lifts the `git push` deny rule (only that entry); pushing uses
  the user's own git credentials. PR Patrol itself still never commits or pushes.
- **Scope:** all review comments on the PR: every unresolved review thread from anyone, and every submitted review with
  a body. Conversation comments go along as context.
- **Where offered:** any open PR with open feedback.
- **Branch and commits (added mid-build):** the fix session works on the PR's own branch name. A fix to code from a
  commit the signed-in user wrote is folded into that commit (fixup + autosquash, then a push with an explicit lease);
  a fix to anyone else's code is a new commit on top. Authorship comes from GitHub's PR commits endpoint
  (`commits.json`, `mine: true/false/null`); `null` is settled while grilling. Rewriting someone else's commit (one
  sitting above the user's) needs the user's say-so.

This reverses SPEC §1 "never drives fix cycles", §7.5 "never drives an agent to address feedback" and §14 "No fix
cycles". The spec is updated to match.

## Design

- **Core:** `Fix/FeedbackContext.swift` (what `.prpatrol/context/feedback.json` and `commits.json` hold),
  `Fix/PushTarget.swift` (URL and branch to push to, validated so a PR-supplied branch name can't carry shell syntax into
  a command the agent types), `Fix/FixSessionPrompt.swift` (the grill-me prompt and the fix contract),
  `Git/FixWorktree.swift` (prepare, inspect, remove).
- **Fix worktree:** `worktrees/<owner>/<repo>/fix-<n>` on a local branch named as the PR's (`-B`, so a stale branch
  of that name in the bare mirror is reset). Created at the PR head and sanitized like a review worktree
  (skip-worktree keeps the swaps out of commits; checked with `git add -A` and with fixup + autosquash). Reused while
  unsettled; recreated at the new head when settled. Re-sanitized on every launch against its current tip. Refuses
  when another fix worktree holds the same branch name (two forks' `patch-1`). Discarding keeps the branch (it may be
  the mirror's HEAD, and holds discarded commits until the next fix resets it). Session transcripts and launch records
  stay in its `.prpatrol/sessions/<id>/`.
- **Sessions:** `RunCoordinator.startFix(prKey:)` reserves the PR's one session, always interactive, with the
  repository's agent settings (no harness layer). No `RunRecord`: a fix session isn't a review and mustn't change chips,
  attention or "reviewed". `SessionInfo.kind` tells them apart.
- **Cleanup:** closing a PR, the startup sweep and "Clean up worktrees now" remove a fix worktree only when settled.
- **UI:** "Fix Feedback" beside Review (Overview, Terminal idle view, Threads tab), a Fix worktree section in Overview
  (path, branch, uncommitted/unpushed, Discard with confirmation), fix-aware terminal toolbar and dialogs.

## Round 2: behind-the-base badge and Open Session (2026-12-07)

Ask: "an indicator when a branch requires a rebase and when it requires a rebase due to merge conflicts", and "an empty
AI session for any PR", to direct it to rebase on the latest main and force-push with lease, or anything else.

- **Status:** `BranchStatus` (behind count, conflicted files) from `rev-list --count` and `merge-tree --write-tree`
  in the mirror. Every poll does it for every open PR whenever head or base moves (fetching only when the mirror lacks
  a commit). Stored on the PR (migration v11) and shown only while it names the PR's current head and base. List badge
  (count, or red "Conflicts"), Overview line.
- **Open Session:** `SessionKind.blank`, the fix session's launch path without the feedback requirement, writing
  `.prpatrol/session.md`. Its opening prompt has the agent read that, say where the branch stands and wait: not
  literally empty, because a bare agent wouldn't know the push URL (fork PRs) or the lease, and the bare mirror has no
  remote-tracking branches. Offered from Overview, the idle Terminal tab and a row's menu.
- **Sparse checkout** for the branch worktree, found needed while testing: with skip-worktree alone, `git rebase`
  refuses whenever the base changed an agent file. Also covers a rebase replaying the PR's own configuration.
- "Fix worktree" is called "branch worktree" in the UI and docs now that both sessions use it; code names unchanged.
- **Run Options:** ⌥-click on Fix Feedback or Open Session opens the sheet with only the tool and the orchestrator's
  model, effort and context; mode is always interactive and post mode doesn't apply.

Owner's answers to the open questions (2026-12-07): ownership is the commit's GitHub author login; Open Session keeps
its briefing; agent pushing stays (after the user agrees); the agent checks the commit identity and asks; sessions on
the branch follow the repository's permission mode; transcripts go with the branch worktree; discard keeps the local
branch. Changed: Run Options on ⌥-click, and the behind/conflicts check for every open PR on each poll (was: eligible
ones on poll, others when viewed).

## Not in this round
- Continuing an ended fix session (`--resume`); a new one reads the feedback and the branch afresh.
- Replying to or resolving threads after a fix; "Re-check Earlier Findings" resolves PR Patrol's own.

Items from this section not built: see .plans/DEFERRED.md. The two left above were built later (see the status below).

## Status of "Not in this round", checked against main (2026-12-17)

- An editable fix prompt: still not built. SPEC §15 lists it as not built and not planned, so it is left out by decision and is not open work.
- Continuing an ended fix session (`--resume`): built later, by Phase 4 of `.plans/completed/ATTENDED-SESSIONS-PLAN.md` (the newest session on a branch can be continued in a terminal).
- Replying to or resolving threads after a fix session: built later, by Phase 6 of `.plans/completed/CLOSED-LOOP-PLAN.md` (answers drafted from the session's `answers.json` and held in Ready to Post).
