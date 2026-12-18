# Manual checks

Features that are built and tested but have not been checked by hand: against a real agent, a real host, or in the running app. The code is on `main` and the tests pass; what is missing is somebody watching it work. Each item says what to check and how, where it came from, and what counts as passing. Tick the box in an item's heading when it passes, and write down what you saw if it does not.

Two limits apply to most of the "someone else's pull request" checks. Every pull request in the sandbox repository is the owner's own, so anything that applies only to other people's pull requests needs a second account, or a repository with another author. And `CrashProbe --other LOGIN` makes the sandbox's one account stand in for an author, in a private home only; it is a simulation, not a pass.

Where a plan gives no numeric target, the item says so rather than invent one. The sources are the three live checks of the survey plan (`.plans/completed/SURVEY-BUGFIX-PLAN.md`; its open half, bug 12, is now in `.plans/DEFERRED.md`), moved here, the owner's list from the 2026-12-17 review, and a scan of the README Status table and the completed plans in `.plans/completed/`. `.plans/PRODUCT-PROPOSALS.md` keeps its own Verification section, which depends on House Standards, and is not repeated here.

Twenty-seven items: 11 named in the owner's review (1 to 11) and 16 found by the scan (12 to 27).

## Named in the owner's review

### [ ] 1. Grok Build: which rule form matches a command alone and nothing longer (bug 12)
- **Check:** Sign in to Grok Build (2.0.13 is installed here but was never signed in). In restricted mode, find which allow-rule form matches a command alone and nothing longer. The plan's words: "Once signed in, check which rule form matches a command alone and nothing longer." Try an allowed `ls` against `lsof`, and an allowed `git diff` against `git difftool -x ...`, the two cases bug 12 gives. PR Patrol now sends only `Bash(cmd *)`; also check the cost the plan names, that an allowed command with no arguments is refused unless Grok Build's own read-only list covers it, and the bare deny form (`--deny 'Bash(git push)'`) added for bug 9 for denied commands of two or more words.
- **The plan's own text** (moved here from its "Open:" list):
  > **Bug 12 was changed without the live check it asked for.** Grok Build isn't signed in on this Mac, so nothing
  > could be run. The bare `Bash(cmd)` allow rule is gone, which can only narrow what restricted mode allows; the cost
  > is that an allowed command with no arguments is refused unless Grok Build's own read-only list covers it. The same
  > goes for the bare deny form added for bug 9. Once signed in, check which rule form matches a command alone and
  > nothing longer.
- **Source:** the survey plan, bug 12 (the first item of its former "Open:" list), now under "Blocked until January 7, 2027" in `.plans/DEFERRED.md`, which has the steps to resume with. Context in `.plans/completed/SURVEY-BUGFIX-PLAN.md`, bugs 9 and 12.
- **Passing:** A form is found that allows the command alone and with arguments, while `lsof` and `git difftool -x ...` are still refused; the bare deny form stops `git push` alone and with arguments. The forms, Grok Build's version and the date go into `docs/agent-cli-notes.md`, as bug 12's SPEC/docs line asks. If no form does both, the narrowing stays and the notes say what it costs.
- **Result so far (2026-12-17, Grok Build 2.0.13, signed in on the Free plan): not done, and a new problem found.** Three headless runs, then "You've hit your usage limit" (next reset January 7). With `--permission-mode dontAsk` **every command ran, whether or not a rule covered it**, even with no allow rule at all, so no allow form could be compared. A deny rule did hold (`--deny 'Bash(zzg difftool *)'` refused `zzg difftool -x foo`), and `--deny 'Bash(zzt *)'` let the bare `zzt` through. What is left, in order: (1) find why `dontAsk` is open here (`--permission-mode default`; a project `.claude/settings.json` with `defaultMode: dontAsk`; this user's `~/.claude/settings.json` has `defaultMode: auto`, which Grok reads, so try with it out of the way); if `dontAsk` can't be made to refuse, PR Patrol's Grok restricted mode restricts nothing and that is a bug of its own; (2) then the allow forms `Bash(cmd)`, `Bash(cmd *)`, `Bash(cmd:*)` and a glob such as `Bash(l[s])` with `Bash(l[s] *)`, each against `cmd`, `cmd a b` and a longer name with the same prefix; (3) the bare deny `Bash(cmd push)`. Details in `docs/agent-cli-notes.md`.

### [x] 2. Copilot: deny rules as PR Patrol now writes them (bug 9)
- **Check:** Run a Copilot CLI session (1.0.124 or later) with the deny rules PR Patrol now emits: a rule of three or more words cut to its first two (`shell(gh pr)`), a second word starting with `-` cut to the first word (`shell(rm:*)`), and a two-word rule for a tool Copilot doesn't list sent as written with a note that it may not hold. The plan's words: "Bug 9: Copilot's matching wasn't run either; the rule forms are from `copilot help permissions` 1.0.124." Try commands that should be refused (`gh pr create --fill`, `rm -rf x`, `git push --force`) and ones that must still run. In a session on the branch, check that plain `git push` still works.
- **The plan's own text** (moved here from its "Open:" list):
  > Bug 9: Copilot's matching wasn't run either; the rule forms are from `copilot help permissions` 1.0.124.
- **Source:** the survey plan's former "Open:" list, second item; `.plans/completed/SURVEY-BUGFIX-PLAN.md`, bug 9.
- **Passing:** Each denied command is refused and each command outside the rules runs. For the two-word rule on a tool Copilot doesn't list, the note PR Patrol shows is right either way (the rule holds, or it doesn't and the note says so). Record Copilot's version and the result in `docs/agent-cli-notes.md`.
- **Result (2026-12-17, Copilot 1.0.124): passes.** `shell(gh pr)`, `shell(rm:*)` and `shell(git push)` refused `gh pr create --fill`, `rm -rf x` and `git push --force`; `gh issue list`, `touch`, `git status` and `ls` ran. With no `git push` rule, as in a session on the branch, plain `git push` ran. The same rules as written (`shell(gh pr create)`, `shell(rm -rf)`, `shell(git push --force)`) refused nothing. A two-word deny for an unlisted tool did not hold for `docker run`, `kubectl delete`, `terraform apply` or `helm install`, so the note is right; it did hold for `make install`. Details in `docs/agent-cli-notes.md`.

### [x] 3. Claude Code: does an empty `CLAUDE_CODE_EFFORT_LEVEL` count as unset (bug 10)
- **Check:** Start Claude Code with `CLAUDE_CODE_EFFORT_LEVEL=` (set, empty) and see whether it behaves as unset, so `--effort` or the default applies. The plan's words: "whether an empty `CLAUDE_CODE_EFFORT_LEVEL` counts as unset wasn't checked live." Do the same with the empty value in an `env` block of `~/.claude/settings.json` and in a `--settings` argument, since PR Patrol pins the chosen effort through `--settings`.
- **The plan's own text** (moved here from its "Open:" list):
  > Bug 10: whether an empty `CLAUDE_CODE_EFFORT_LEVEL` counts as unset wasn't checked live.
- **Source:** the survey plan's former "Open:" list, third item; `.plans/completed/SURVEY-BUGFIX-PLAN.md`, bug 10, "What to pin for Claude".
- **Passing:** The answer is recorded in `docs/agent-cli-notes.md`. If empty counts as unset, PR Patrol can pin `""` when no effort is chosen, so a settings `env` block can't set one; today nothing is pinned then. If it does not, the current behaviour stands: a chosen effort is pinned and nothing is pinned otherwise.
- **Result (2026-12-17, Claude Code 2.1.352): passes; empty counts as unset** in the launch environment, in a settings `env` block (user file and project file) and in `--settings`. Checked in the `output_config.effort` of the request, logged by a local stub standing in for the API. An empty value in `--settings` also overrides a non-empty one in the launch environment or a settings file, and a pinned level beats all of them and `--effort`. Pinning `""` when no effort is chosen is therefore possible, but the code still pins nothing then (decision 10); that is yours to change. Not tried: `/effort` in a terminal session. Details in `docs/agent-cli-notes.md`.

### [ ] 4. Queue Autopilot's interface, Phase 6
- **Check:** Run the app (`make run`) with autopilot on and a short settle time against the sandbox repository, and use each screen the phase built: Settings (General and Repositories), the attention reasons and row lines, the Risk sort, the sweep (its sheet and its headless runs; Your Move, the menu bar and the digest), the Autopilot entry with the settle timer ("Reviews in 00:02:01", and why one that can't start can't), Take Over, Copilot's headless view, the trigger shown in History and Findings, and Ready to Post's reason labels and the mark on a row that will post on its own. The plan: "Done 2026-12-10, compiled and tested, not driven by hand." Three additions of 2026-12-17 are not driven by hand either, and belong to this check: the lines under Autopilot in Settings → General and in a repository's Autopilot section (what automatic reviews run with, where the mode came from, the cap, and each tool's notes, which should change as the pickers do, an unsaved edit included); Run Options' Permissions and Sandbox commands rows, and its note when retrying an automatic run; and the Autopilot entry's "No free place" reason with one of your own headless reviews holding the only place.
- **Source:** `.plans/completed/QUEUE-AUTOPILOT-PLAN.md`, Phase 6 and its Status; README Status table, Queue Autopilot row.
- **Passing:** Each screen shows what Phase 6 and SPEC section 11 describe, changes made in Settings persist, and Take Over stops a headless review and continues the same conversation in a terminal.

### [ ] 5. Closed-loop's interface, Phase 7
- **Check:** In the running app, on a sandbox pull request with a reply to one of PR Patrol's threads (a second account, or `CrashProbe --other`), use each screen the phase built: the Your Move reasons and row lines ("Talk to the author", answers ready, "Autopilot answered N replies"); the Threads tab's held answers with Edit, Post, Finish and Close; the Findings tab's editable resolve answer; Ready to Post rows for both kinds, with Close, the editor, Save and Use the Draft, and no Post Anyway where a resolution's commit isn't pushed; the two new Settings keys (reply settle, rounds before "Talk to the author", and the per-repository ones); the Briefing line "change since your review at <sha> given" and "N replies to answer"; and the follow-ups under "Up next" in the Autopilot entry. The Phase 8 report: "Nothing could be clicked through."
- **Source:** `.plans/completed/CLOSED-LOOP-PLAN.md`, Phase 7 and Phase 8; README Status table, Closed-loop row.
- **Passing:** Each screen shows what Phase 7 describes; an edited answer posts as edited and an unedited one as drafted; Close sends nothing; a post cut short shows "Replied; not resolved yet" and Finish completes it.

### [ ] 6. Posting a split proposal from Ready to Post
- **Check:** On someone else's pull request, run a review with a harness whose rules ask for one concern per pull request, so the agent proposes a split (this worked in the sandbox on the owner's own pull request). The proposal should wait in Ready to Post as its own kind; click Post. A split proposal is a conversation comment and goes only on a click, whatever the gate (SPEC 8.5). The Change Brief plan's results: not exercised in the running app, since every sandbox pull request is the owner's own.
- **Source:** `.plans/completed/CHANGE-BRIEF-PLAN.md`, Phase 8 ("a split proposal posted from Ready to Post"); README, "Change Brief, as verified".
- **Passing:** One conversation comment headed "Suggested split into a stack" appears on the pull request, with the reason, one line for each part and a folded "For your agent" block, and with mentions and links made safe; the row settles and posting again sends nothing more; the proposal is held for the click even with the gate off.

### [ ] 7. GitHub's `updatePullRequestBranch` against a real host
- **Check:** On a sandbox pull request whose branch is behind its base, click Rebase; then do the same for a stack, rebasing the bottom pull request. PR Patrol asks GitHub through the GraphQL `updatePullRequestBranch` mutation with `REBASE` and the head as just fetched as `expectedHeadOid`. It has been called only against a mock that rebases as GitHub does. Also make GitHub refuse a rebase (a conflicting change on the base) to see the rebase session open, and let the branch move between the fetch and the click.
- **Source:** `.plans/completed/GITHUB-REBASE-FIX-STACK-PLAN.md`, Status and "Rebase through GitHub"; README Status table.
- **Passing:** GitHub rebases the branch ("Update with rebase"), an approval on it stays, a branch that moved meanwhile is left alone, the pull request shows "Reading the change back from GitHub…" and then the new head, the pull requests stacked on it are rebased parent first with a notice that compares each one's change and commit count, and a refusal opens a rebase session that says what GitHub said.

### [ ] 8. A Review Stack session run by a real agent
- **Check:** On a stack of at least two sandbox pull requests, use Review Stack and let a real agent run the one terminal session. The plans record that Review Stack as one session has been covered by tests with a fake agent only.
- **Source:** `.plans/completed/ATTENDED-SESSIONS-PLAN.md`; README Status table, "Attended reviews, batches in terminals, Review Stack as one session…" row.
- **Passing:** One session reviews the chosen members bottom-up, each member keeps its own run, findings and brief and posts to its own pull request, the other members' Terminal tabs point to the session, ending, cancelling or continuing it acts on every member, and approved members start off in the list.

### [ ] 9. Queue Autopilot: the two-week comparison
- **Check:** Before turning autopilot on at the work machine, run the plan's baseline queries there, read-only against `~/PRPatrol/state.sqlite` (the sandbox database held no pull requests of others, so there is no baseline here). After two weeks run them again and compare with the plan's measures: time from eligible to first review; the share of approved pull requests reviewed at their final head; and how many autopilot findings were dismissed or closed with "Nothing to Post", against manual runs, as a noise check ahead of House Standards.
- **Source:** `.plans/completed/QUEUE-AUTOPILOT-PLAN.md`, "Baseline" and "Verification: how we'd know it worked".
- **Passing:** The plan sets no numeric target. It implies a shorter time to first review, a higher share reviewed at the final head, and a dismissed or "Nothing to Post" share for autopilot that is not clearly worse than for manual runs. The plan also says the latency figure shows whether to revisit "Autopilot doesn't act while locked".

### [ ] 10. Change Brief: the two-week comparison
- **Check:** Run the plan's baseline queries on the work machine before turning the brief on, and again after two weeks: the share of approved pull requests reviewed at their final head; the time from eligible to approval for pull requests over 600 changed lines; how many claims were not found or partial, and how many of those the owner left out in triage, as a noise check; and split proposals posted, and how many of those pull requests were then split or replaced.
- **Source:** `.plans/completed/CHANGE-BRIEF-PLAN.md`, "Baseline" and "Verification: how we'd know it worked".
- **Passing:** The plan sets no numeric target. It implies a higher share reviewed at the final head, a shorter time to approval for large pull requests, few claims left out in triage, and some proposals followed by a real split. Its Risks section also asks whether reviews got narrower, which later finding counts per run would show.

### [ ] 11. Closed-loop: the two-week comparison
- **Check:** Run the plan's baseline queries on the work machine before turning Closed-loop on, and again after two weeks: rounds per PR Patrol thread; time from last push to approval; drafted answers posted as written, posted after an edit, and closed unsent, per verdict, as a noise check ahead of House Standards; and threads that reached "Talk to the author".
- **Source:** `.plans/completed/CLOSED-LOOP-PLAN.md`, "Baseline" and "Verification: how we'd know it worked".
- **Passing:** The plan sets no numeric target. It implies fewer rounds per thread and a shorter time from last push to approval, with most drafted answers posted as written or lightly edited.

## Found by scanning the README Status table and the completed plans

### [ ] 12. A real agent reviewing someone else's pull request automatically
- **Check:** Turn autopilot on for a repository with another author's pull requests (a second account is enough) and let a real agent review one after its settle time. The Status line: "no real agent has reviewed a pull request automatically, nothing of someone else's has been reviewed (every sandbox pull request is this account's own)". `auto` mode and Sandbox commands were run headless with real Claude Code, Copilot and Cursor in throwaway folders, and autopilot was crash-tested with a fake agent.
- **Source:** `.plans/completed/QUEUE-AUTOPILOT-PLAN.md`, Status and Phase 7; README Status table.
- **Passing:** The review starts after the settle time and only while the screen is unlocked, runs in `auto` mode within the cap, posts or is held as the gate says, and posts once.

### [ ] 13. A real agent answering a reply, and a reply from a second account
- **Check:** On someone else's pull request, with a reply from a second account to one of PR Patrol's threads, let a real agent run a follow-up and a post-fix answer. Also repeat the two kills the crash run didn't do for real: a kill between a run's end and its drafts being made (the rows were deleted instead), and a kill between a resolve and its dismissal (`CrashProbe post-held --die after-resolve` exists and wasn't run).
- **Source:** `.plans/completed/CLOSED-LOOP-PLAN.md`, Phase 8 ("Not done for real") and "Not tried: a reply or resolve from a second account"; README, "Closed loop after a crash".
- **Passing:** The answer's verdict matches the code (resolve, counter or concede), a counter or concession waits for a click, nothing is sent twice after either kill, and the next start finishes the step that was cut short.

### [ ] 14. Change Brief: posting, Create Stack's rare paths, the verify-yourself mark
- **Check:** On someone else's pull request, post the brief's mismatches and questions from the Findings tab and from Ready to Post. In the sandbox, take Create Stack through its warnings and second click, a failure and Retry, and Create Stack… after the sheet was closed (covered by tests against a mock GitHub and a local git remote). Mark a verify-yourself item looked at; SwiftUI's disclosure didn't open through accessibility actions or synthesized clicks.
- **Source:** `.plans/completed/CHANGE-BRIEF-PLAN.md`, "Not exercised by running the app, and why"; README, "Change Brief, as verified".
- **Passing:** The review body carries "Description vs. code" and "Questions for the author" as SPEC 8.1 describes, once and not again on a later post; Create shows each warning, a failure stops creation, Retry creates only the rest, and nothing is closed or deleted; a verify-yourself item marked looked at stays marked.

### [ ] 15. Briefs from Cursor, Copilot and Grok Build
- **Check:** Run a full review with each of the three and see that a valid `brief.json` arrives and is shown. Only Claude Code has produced a brief so far.
- **Source:** `.plans/completed/CHANGE-BRIEF-PLAN.md`, "Not exercised by running the app, and why"; README, "Change Brief, as verified".
- **Passing:** Each tool's run writes a brief that validates and shows in Overview, or fails with a clear reason and the run's findings are kept.

### [ ] 16. A fine-grained token for GitHub writes
- **Check:** Create and edit a pull request and post a conversation comment with a fine-grained token that has only the permissions the plan names (Pull requests: write, or Issues: write for the comment), and run Settings, Repositories, Check access. The plan: "Not tried with such a token."
- **Source:** `.plans/completed/CHANGE-BRIEF-PLAN.md`, "GitHub writes, on the sandbox".
- **Passing:** The three writes succeed with only those permissions, and Check access names Pull requests: write when a token lacks it.

### [ ] 17. The render check against a comment actually posted
- **Check:** Post a comment with images from allowed and disallowed domains and compare what GitHub loaded with what the check predicted (the corpus was measured with `POST /markdown`, not with a posted comment). Then look at the new warnings and the held reason in the running app. `python3 -I Tests/Fixtures/measure-render-corpus.py` asks GitHub again for the corpus.
- **Source:** `.plans/completed/RENDER-CHECK-PLAN.md`, Status; README Status table, render check row.
- **Passing:** Every image GitHub loads from a disallowed domain is one the check held; the warnings and the Ready to Post reason read clearly; a held comment posts as it is when the user posts it.

### [ ] 18. The improvements-round screens, and "Ask the Agent to Fix It"
- **Check:** Drive each screen of the round in the running app: the briefing, findings checking (excerpts, confidence sort, Dismiss and Undo, key shortcuts), Your Move and its sidebar entries, snooze, pin and mute, the after-a-push section and Re-check, recovery (Retry with…, the head-drift and pending-review banners), batches and the queue panel, and the instruction switches. Also use "Ask the Agent to Fix It" in a live session: it types a line and sends Return as a separate keystroke 200 ms later, "unproven against a real TUI".
- **Source:** `.plans/completed/INITIAL-IMPROVEMENTS-PLAN.md`, Phases 2 to 8 ("Compiled only", "Not run by hand"); README Status table.
- **Passing:** Each screen does what its phase report says; the typed line arrives in the agent's input as a line and is submitted, not pasted and left waiting.

### [ ] 19. Attended sessions in the running app
- **Check:** In the app, use an attended review, a batch in terminals (Review N Selected), unrestricted Open Session, and kept sessions on the branch (continue a session, quit and reopen). The plan: "Compiled and tested (fake agent, mock GitHub); not yet driven by hand in the running app."
- **Source:** `.plans/completed/ATTENDED-SESSIONS-PLAN.md`, Status; README Status table.
- **Passing:** A manual review always opens a terminal, never a background run; Open Session has every permission and no deny rule; a session on the branch is recorded, can be continued while its pull request is open and its worktrees exist, and comes back after a quit.

### [ ] 20. A fix session in the running app
- **Check:** Open Fix Feedback on a sandbox pull request with open threads and let a real agent interview you, fix, commit and push once you agree; end the session and check the drafted answers in Ready to Post. The plan: "compiled and tested only, not run in the app". The Closed-loop crash run used a stand-in for a fix session, not an agent.
- **Source:** `.plans/completed/FIX-SESSIONS-PLAN.md`, Status.
- **Passing:** The agent grills first, works in the fix worktree on the branch, pushes only after you agree, and at the end drafts an answer for each thread it addressed; discard keeps the local branch.

### [ ] 21. A stack-aware review in the running app
- **Check:** Review a pull request that has another stacked on it, with a real agent, and read the result: a finding the pull request above deals with should carry the "Fixed later in the stack" note and show as later in stack in the Findings tab. Then close the pull request that holds the fix without merging, and wait for a poll. The plan: "compiled and tested only, not run in the app".
- **Source:** `.plans/completed/STACKED-REVIEWS-PLAN.md`, Status; README, "Stacked pull requests".
- **Passing:** The finding is posted with the note naming the pull request above; after the fix goes away the lower pull request moves to Your Move with "The fix in #N may be gone", a `stackFixLost` notification arrives, and Re-check Earlier Findings is offered.

### [ ] 22. The screens added for "nothing lost on a quit or crash", and terminals' agents on SIGHUP
- **Check:** In the running app, see the Finish Posting label, the paused queue panel with Resume and Discard, the stacks-not-rebased banner and rows, the restored sort and sidebar, and the quit dialog's added sentence; `AppModel`'s restore calls have no tests. Also kill the app while a hosted terminal has an agent running and see whether the agent gets SIGHUP and ends ("a terminal's agent is a child of a pty and should get SIGHUP when the app dies, which was not checked").
- **Source:** `.plans/completed/PERSIST-STATE-PLAN.md`, "What was not run".
- **Passing:** Each screen shows what the plan describes after a real quit and crash; the terminal's agent does not outlive the app. If it does outlive it, `ProcessJournal`, which covers headless agents only, needs to cover terminals as well.

### [ ] 23. Rebase, Review Stack choices and Fix Stack: the sheets and buttons
- **Check:** In the running app, use the Review Stack sheet (approved members off and marked, a switch for each member, why a member can't be reviewed), the Fix Stack sheet (members with open feedback on, one without feedback switched on) and the Rebase button, and let a real agent run one Fix Stack session through to its end. The plan: "the sheets and buttons are compiled, not driven by hand".
- **Source:** `.plans/completed/GITHUB-REBASE-FIX-STACK-PLAN.md`, Status; README Status table.
- **Passing:** The sheets list and default as the plan says; a Fix Stack session fixes bottom-up in each member's own worktree, asks about folding fixes into commits for a member with others stacked on it, pushes each once you agree, and at its end the pull requests above each one that moved are rebased through GitHub.

### [ ] 24. Grok Build, end to end, and its opt-ins
- **Check:** Sign in to Grok Build and run a headless review and a terminal session. Then try the per-repository opt-ins on the sandbox repository: `grok.trust`, `grok.hardened` (`--no-memory` and `--deny 'Read(**/.grok/auth.json)'`) and `grok.sandbox` (`workspace`, `read-only`, `strict`). The README row says "Unverified": built from documentation, models found on 2.0.13, never signed in or run. The weigh-in notes that `strict` "probably stops git reaching the mirror" and `read-only` "blocks writes to the working directory".
- **Source:** README Status table; `.plans/completed/INITIAL-IMPROVEMENTS-PLAN.md`, Weigh-in; `.plans/completed/QUEUE-AUTOPILOT-PLAN.md` (Grok has no `auto` or sandbox here). Item 1 covers the survey's check of its rule forms.
- **Passing:** A review completes and writes valid findings; each opt-in does what `docs/agent-cli-notes.md` says, or the notes are corrected; the adapter's unverified flags are confirmed or fixed.

### [ ] 25. Cursor and Copilot: interactive sessions and resume
- **Check:** Open an interactive session in Cursor (`cursor-agent`) and Copilot, and continue one. The README row: "Interactive sessions and resume not yet tried". Cursor can't be continued (it gives no session id at the start), so for it the check is that PR Patrol says so.
- **Source:** README Status table, Cursor CLI and Copilot CLI rows.
- **Passing:** Each tool starts a session with the instructions and permissions PR Patrol chose; Copilot resumes the same conversation; Cursor's refusal to continue says why.

### [ ] 26. GitHub Enterprise Server
- **Check:** Point a repository at a GitHub Enterprise Server host, poll, review and post. The README row: "Unverified. Tested against mocks only".
- **Source:** README Status table.
- **Passing:** Polling, a review, posting, replying and resolving all work, and links and the compare link use the host's own address.

### [ ] 27. Keychain token authentication
- **Check:** Set up a host with a token stored in the Keychain in place of `gh`, and run a poll and a post. The README row: "Not exercised against a live host".
- **Source:** README Status table.
- **Passing:** The token is read from the Keychain, nothing is asked for twice, and a missing or revoked token is reported plainly.
