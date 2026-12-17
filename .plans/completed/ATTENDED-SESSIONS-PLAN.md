# PR Patrol — Attended sessions

Status: **Phases 1–6 done 2026-12-09**, on branch `attended-sessions` from `1a4cfb3` on `main`. Compiled and tested (fake agent, mock GitHub); not yet driven by hand in the running app.

## The ask

The owner, on 2026-12-08 and 2026-12-09, after a Review Stack ran each member headless and flooded the Terminal tab
with raw agent output:

- "If I am manually triggering a review in the app, it should never be a background."
- A stack review "may appear to start several at once, when in reality it should just be one".
- Open Session "should have no restrictions. It's intended to be an escape hatch."
- Earlier sessions "do not appear, particularly if the app crashes in the middle of a running session that was never
  ended". Sessions on the branch keep no record at all (`SessionKind.isOnBranch`: "keeps no run record"), so they
  vanish whether they end cleanly or not.
- A test copy of the app that another Claude session started with `-prpatrolHome` was still running. `make run`'s
  `open` brought that copy forward instead of starting the new build, and nothing in its window said so.

Owner's decisions (2026-12-09, "Yes, make those changes"):

1. Every review the user starts runs in a terminal: Review, Review Again, Re-check, Retry and Run Options, whatever
   `review.mode` or a harness says. `review.mode` is for reviews PR Patrol starts itself (Queue Autopilot). The Review
   menu loses its Interactive and Headless entries, and Run Options its mode picker.
2. **Review Stack** is one attended session over the chosen members, bottom up, as Fix Stack is for fixes. Each member
   keeps its own run record, findings and posting.
3. **Review N Selected…** opens a terminal per pull request, at most `maxConcurrent` at once, the rest waiting their
   turn.
4. **Open Session** runs unrestricted: every permission granted, no deny rules, no rules in its prompt beyond the facts
   of where it is.
5. Sessions on the branch (Open Session, Fix, Fix Stack, Rebase, Split into Stack) are recorded, survive a crash as
   interrupted, are listed per pull request, and can be continued in a terminal.
6. A copy of the app on a home other than `~/PRPatrol` says so in its window, and `make run` refuses while a copy is
   already running.

## Numbers this plan takes

Read from the plans on `main` and on the `house-standards-plan`, `closed-loop-plan` and `queue-autopilot` branches:
Queue Autopilot holds review contract 5 and migration v13; Change Brief built review contract 6, branch contract 5,
v14 and v16; Closed-loop holds review contract 7, branch contract 6 and v15; House Standards holds review contract 8
and v17.

- **Migration v18**, registered after v16.
- **Branch-session contract v7** (the blank session's rules change).
- The review contract is unchanged: each member of a stack session reads its own `prompt.md` as rendered today. The
  stack session's own prompt is `StackReviewPrompt`, version 1.

## Design

### 1. Attended reviews

- `RunRequest.attended` (default true): started by the user, so always `.interactive`. `RunCoordinator.prepare` uses
  it in place of `settings.mode`; the run records `interactive`. Queue Autopilot will start its runs with `false`.
- `ReviewButton` loses the "With the default harness" section. `RunOptionsSheet` drops the mode picker for reviews.
  Settings says `review.mode` applies to reviews PR Patrol starts itself.

### 2. Review N Selected

- `BatchReview.requests` stop forcing `.headless`. `AppModel.reviewBatch` queues them in `reviewQueue` and a pump
  starts the next whenever fewer than `maxConcurrent` attended reviews are running or preparing. A queued pull request
  shows "Waiting for a free slot" in its Terminal tab with Cancel. The queue is the app's and isn't kept across a
  quit: it is a list of clicks not yet acted on.
- Starting a queued one doesn't move the selection or the tab.

### 3. Review Stack as one session

- `RunCoordinator.startReviewStack(_ requests: [RunRequest])`, bottom up, one repository, one harness and tool. It
  reserves every member before its first suspension (as `startFixStack` does), the lowest as the anchor and the others
  `heldBy` it. Each member gets its own run id, run record, review worktree, `prompt.md`, artifacts and findings and
  brief monitors, exactly as a single review prepares them (`prepare` is split so both use the same steps). Every
  member's run carries `sessionGroup` = the anchor's run id and the one shared agent session id.
- The agent starts once, in the anchor's worktree, with the others added as directories, and reads
  `.prpatrol/stack-review.md`: the members in order, each with its worktree, and the instruction to follow each one's
  own `prompt.md` for that pull request only, writing that worktree's `findings.json` (and `brief.json`), finishing one
  before starting the next.
- In restricted permission mode, Claude Code and Copilot also get write rules for each member's `.prpatrol/`.
- The session ends for every member at once. `terminalEnded` and `cancel` act on the whole group. Each member is
  judged as a single attended review is (findings ready, cancelled, failed, finished).
- Continue in Terminal on any member's run continues the group: every member still open is reserved, its worktree
  restored at its run's head, and the agent resumed in the anchor's worktree. If the anchor's pull request is gone, it
  is refused: the agent's own record of the session belongs to that folder.
- The sheet says "one session, bottom up" and starts `model.reviewStack`. Held members' Terminal tabs say "Part of a
  Review Stack session" and point to the anchor.
- `sessionCount` counts sessions, not pull requests (`heldBy == nil`).

### 4. Open Session unrestricted

- `launchOnBranch` for `.blank`: permissions `allowAll` with the configured directories, no denied commands, no Grok
  hardening or sandbox, and Copilot's built-in MCP servers left on (`LaunchRequest.unrestricted`). The deny files it
  writes into the worktree are empty, replacing any an earlier session left.
- Its prompt keeps the facts (pull request, worktree, branch, base, push commands) and drops the rules: no "push only
  when I say so", no ban on posting, no untrusted-data clause. Branch contract v7.

### 5. Recorded sessions on the branch

- Migration v18: table `branchSessions` (id, prKey of the anchor, prKeys JSON, kind, agent, sessionId, model, effort,
  context, worktrees JSON, status `running | ended | interrupted`, startedAt, endedAt, exitStatus), and
  `runs.sessionGroup`.
- Saved when the agent is about to start; ended with the exit status when the terminal reports in; `running` rows
  become `interrupted` at launch (`failInterruptedRuns`). On launch, a session folder left in a branch worktree
  (`.prpatrol/sessions/<id>/launch.json`) that has no row is imported as interrupted, with the session id from its
  launch arguments.
- The Runs tab lists them as "Sessions on the branch" under the reviews, with kind, tool, status and times, and
  Continue in Terminal for the newest on its pull request while its worktree is there and the tool preassigns session
  ids (Claude Code, Copilot, Grok Build). Continuing reserves every pull request it held, rewrites the agent's files
  with today's permissions for its kind, and resumes in the same worktree; the transcript is appended to.

### 6. Test copies

- The main window's title and the menu-bar menu name the home when it isn't `~/PRPatrol`.
- `make run` refuses, naming the process and its arguments, when a PR Patrol is already running: `open` would only
  bring that one forward.

## Phases

1. Attended reviews and Review N Selected (items 1 and 2), tests.
2. Review Stack as one session (item 3), tests.
3. Open Session unrestricted (item 4), tests.
4. Recorded sessions on the branch and continuing them (item 5), migration v18, tests.
5. Test copies (item 6).
6. SPEC and README; then SPEC aligned with every plan and with the code as built (the owner's ask of 2026-12-09).

Each phase is committed on `attended-sessions`; at the end `main` is fast-forwarded locally and nothing is pushed.

## Tests

- `prepare` with `attended` ignores a headless config and harness; `RunRequest(repeating:)` of a headless run starts
  interactive.
- A stack session: one launch for three members, three run records sharing `sessionGroup` and session id, the others
  added as directories, `stack-review.md` listing them bottom up; findings written in a held member's worktree reach
  that member's run; ending it finishes all three; a member with a session already refuses the whole start; cancel on
  a held member cancels the group; resume reserves the group.
- Blank session arguments for each tool: no deny rules, unrestricted flags; its prompt has no Rules section.
- `branchSessions`: saved on launch, ended on exit, interrupted at launch, imported from a leftover folder, resumed with
  the stored session id.

## Superseded

- **Review N Selected's queue "isn't kept across a quit: it is a list of clicks not yet acted on" (Design, 2).** Replaced by `.plans/completed/PERSIST-STATE-PLAN.md`: the queue is kept as it changes and comes back paused after a quit, for Resume or Discard (SPEC §11 and §14).
