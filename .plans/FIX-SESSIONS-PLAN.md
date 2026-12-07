# PR Patrol — Fix sessions

Status: **built 2026-12-07, tests 386 → 404 (74 → 77 suites), all passing; compiled and tested only, not run in the
app.** On `improvements`, uncommitted, alongside the earlier uncommitted permissions and profile-name work. Not
committed until asked.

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

## Not in this round
- An editable fix prompt (it is app-owned, like the contract).
- Continuing an ended fix session (`--resume`); a new one reads the feedback and the branch afresh.
- Replying to or resolving threads after a fix; "Re-check Earlier Findings" resolves PR Patrol's own.
