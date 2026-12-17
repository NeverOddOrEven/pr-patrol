# PR Patrol — Nothing lost when the app quits or crashes

Status: **built 2026-12-09 on `persist-state-across-quit`, 633 tests in 123 suites passing. Crash-tested against the
sandbox repository: a real process killed mid-run and at three points mid-post. The interface changes are compiled, not driven by hand
(see "What was not run").** Local commits, merged into `main` locally, not pushed.

## The ask

"Nothing lost when the app quits or crashes." Audit what is only in memory, say what a quit and a crash lose and what to
do about each, wait for the owner's answer, then build, test crashes as well as clean quits against the sandbox
repository, and update SPEC.md. The owner's answer: commit the earlier spec and plan edits, then do all of it.

## Audit and what was done

| What | Where it lived | A quit or crash loses | Done |
|---|---|---|---|
| The reason a post did or didn't happen (GitHub's error, a moved head, the user's pending review, warnings) | `AppModel.posts[runID].note` | all of it | Kept on the run (`postNote`, `postNoteAt`; v19). Feedback on other clicks stays in memory |
| A dismissed findings banner | `AppModel.dismissedFindingsBanners` | the dismissal | Kept as a digest of the findings it was dismissed for (`bannerDismissed`; v19) |
| Reviews waiting for a terminal | `AppModel.reviewQueue` | all of them, without a word | Kept as it changes, including one taken off the queue with no run yet (`reviewQueue`; v21). Restored paused: Resume or Discard |
| A post cut short | nowhere | which of review, links, replies and deferrals had happened | A journal row from before the first write to the end (`postJournal`; v20). Recovery reads GitHub, records what landed, says what is left, offers Finish Posting; never re-sends |
| The heads a session on the branch started from | `Session.startHeads` | the stack rebase for pushes made before the quit; Continue reset them | Kept on the session (`branchSessions.startHeads`; v22) until followed up. Offered at start, not done |
| Rebase notices after a session | `sessionNotice` | the notice | Kept as an already-seen `stackRebased` event |
| Run files | `SafeDirectory.write` deleted, then wrote | a kill in between left `findings.json`, `meta.json` or `brief.json` missing or cut short | Written to a temporary file, synced, renamed over the target |
| A review cut short | shown as Failed | its meaning | `RunStatus.interrupted`: not failed, not an attempt, Retry offered, "Review interrupted" in Your Move |
| Headless findings | copied to the run folder only when the run exited | the findings, on a crash | Copied on arrival (`received` saves first) |
| Headless session id and reported model | memory until exit | Continue and Take Over after a crash | Recorded as the stream gives them |
| Agents a crash leaves running | their own process group; `killAll` only on a clean terminate | an agent still spending and writing into a worktree | `ProcessJournal`: one file per agent (pid and kernel start time of the agent and of the app); ended at start |
| Toolbar sort and last sidebar item | memory | the choice | `UserDefaults` |

Left in memory on purpose, because the next start reads them back from GitHub or a worktree, or they belong to a window
or a terminal: `awaitingSync` (the first poll after launch is due at once), `approvalsInFlight`, `rebasing`,
`resolvingThreads`, `pendingReviewWarnings` (worked out when a review starts), `answeredAboutClosed` (sessions don't
survive a restart), `splitPending` (rebuilt when the Brief is shown), `headlessOutput` (the transcript is written to
the run folder as it arrives), `startingQueued`, `preparing`, modal state, caches and the hosted terminals.

Not done here: putting queued headless runs back at start. They are marked interrupted. It belongs to Queue Autopilot's
Phase 3, where priority and the daily cap decide it; the requirement is in that plan (item 8).

## Migrations

v19 `runs.postNote`, `postNoteAt`, `bannerDismissed`; v20 `postJournal`; v21 `reviewQueue`; v22
`branchSessions.startHeads`. They apply in registration order, not by name. v13, v15 and v17 stay reserved for other
plans, and v14, v16 and v18 are taken. A copy of a real v18-era database opened and migrated cleanly (15 migrations
to 19, its four runs read as before).

## How a post survives a crash

`PostingService.post` writes the journal row, sends, records, links, replies, notes deferrals and writes `posted.json`,
removing the row at the end whether it went through or failed with an answer. Every step is idempotent because
`gather` reads GitHub for PR Patrol's markers. `reconcileLanded` is the read-only half: it records findings found on
GitHub that were never recorded, repairs a recorded finding that lost its thread link, notes deferrals a cut-short post
never did, and settles a run whose review carried only a summary. It runs at start (`recoverInterruptedPosts`, in the
background, because it reads GitHub), at every `preview`, and before every post. A run that can't be posted from any
more (its folder or repository is gone) drops its row; a network failure leaves it for the next start.

## Crash results

Real processes killed with SIGKILL by `CrashProbe` (`Sources/CrashProbe`), a private home, the fake agent and the
sandbox repository. "Before" is the build at the start of this round.

| Scenario | Before | After |
|---|---|---|
| Killed mid-run, `findings.json` in the worktree, agent still going | Run `failed`. No `findings.json` in the run folder, so the app showed none; it existed only in the worktree. The agent survived as an orphan and was killed by hand | Orphan ended at the next start. Run `interrupted`. Findings in the run folder, the app shows 1 finding, session id recorded. Posting them sent one review, once |
| Killed right after GitHub took the review | Run still Findings waiting, no reason. A click said "No new findings to post" and settled the run `posted` with no review id, no finding records and no thread links | Recorded at start from GitHub: finding posted and linked to its thread, review id set, `posted.json` written, the run `posted`, a note saying so. A click sent nothing; GitHub kept one review |
| Killed before the review was sent | Not part of the baseline | Nothing sent (5 reviews before and after). Note says so, run still Findings waiting. One click sent one review; a second sent nothing |
| Killed after the review was recorded and the comments read back | Not part of the baseline | Run `posted`, but the finding had no thread or comment id: a gap in this round's first recovery. Now repaired from GitHub's markers on the next look |
| Pending post mode | Predicted wrong. The audit said a pending review would block the click; it didn't, and a click recovered as above | Not rerun against GitHub; the unit tests cover the journal for every mode |

Not crash-tested against GitHub: a kill between a reply and its resolve, or between two replies. The unit tests cover
a replies-only post cut short and a reply sent but not resolved.

## What was not run

Compiled, and the logic under them tested, but not driven by hand in the app: the Finish Posting label, the paused
queue panel and its Resume and Discard, the stacks-not-rebased banner and rows, the restored sort and sidebar, the quit
dialog's added sentence, and `AppModel`'s restore calls. `AppModel` is in the app target, which has no tests. Hosted
terminals were not killed: a terminal's agent is a child of a pty and should get SIGHUP when the app dies, which was not
checked, so `ProcessJournal` covers headless agents only.

## Known limits

- A review taken off the queue stays kept until its run exists; if the crash comes after the run record is made but
  before the start returns, Resume offers it again beside the interrupted session.
- Finish Posting is shown for the run found at this start. After another restart the kept note still explains, and the
  button reads Post.
- Only agents are journaled, not the short `git` commands, so a first clone cut short by a crash is not ended.

## Status of "Not done here", checked against main (2026-12-17)

- Putting queued headless runs back at start: built by Phase 3 of `.plans/completed/QUEUE-AUTOPILOT-PLAN.md` (`AutopilotDriver` puts back the runs that were waiting for a place, in their original order, manual first).
