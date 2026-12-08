# PR Patrol — Queue Autopilot

Status: **planned 2026-12-08, not started; Phase 1 next.** Built before proposals 2–4 are planned (owner, 2026-12-08):
later plans take the next contract version and migration, and extend Ready to Post with their own kinds. Written against `4c2aa45` on `main`, on branch `queue-autopilot`. Proposal 1
of `.plans/PRODUCT-PROPOSALS.md`, settled by interview.

## The ask

"Start reviews before I get there." The review queue is overloaded and AI-written pull requests wait longest to be picked
up. PR Patrol should have the agent's review done, and normally posted, before the owner opens the pull request, and
spend the owner's attention only where judgement is needed.

Owner's decisions (2026-12-08, by interview):
- **Trigger: settle only.** Someone else's eligible pull request is reviewed automatically once its content hasn't
  changed for the settle time (default **4h**, configurable). No grace period after it becomes eligible: the proposal's
  "unreviewed within 24h" condition is dropped, because it would make autopilot a stale-PR sweeper and leave pickup
  latency as it is.
- **Locked screen: unchanged.** Polling still stops while the screen is locked (SPEC §9), so autopilot acts only while
  the owner is unlocked. A review that has started keeps running while locked, as now.
- **After a push: re-check only.** A reviewed pull request whose content changes, then settles, gets the "Re-check
  earlier findings" harness automatically, and only while it has open PR Patrol threads. New code waits for the owner
  ("Updated since your review"), as today.
- **Own pull requests: never.** Autopilot reviews others' pull requests only.
- **Others' approval: skip.** A pull request that anyone has approved at its current content is left alone. Changes
  requested or comments from others don't stop it.
- **Backlog: included.** Turning autopilot on makes every settled, unreviewed eligible pull request in the repository a
  candidate at once, oldest eligible first.
- **Budget: no cap by default.** An optional daily cap exists. Without it only `maxConcurrent` limits autopilot.
- **Posting: acts by default** (decided 2026-12-08 with the proposals). Findings post inline as soon as the run validates.
  A manual gate, global or per repository and off by default, holds them in **Ready to Post** instead.
- **Safeguards on every post**, attended or not: @mentions are neutralised and only https links survive.
- **Sweep follows autopilot.** "Review N unreviewed" opens the batch sheet with the autopilot post setting preselected
  (post, or Ready to Post with the gate on), not triage.
- **Permissions: configurable, two separate settings.**
  - A new **`auto` permission mode**, usable for any review: each tool's own classifier decides each tool call.
    Autopilot runs default to it.
  - A separate **Sandbox commands** switch, off by default, global and per repository. When on, each tool's OS sandbox
    is turned on (network off, writes only in the worktree), and the contract tells the agent the limits so it doesn't
    spend the review fighting them. The owner's worry is that a sandbox will be too restrictive for real reviews, so it
    stays opt-in and the classifier is useful on its own.

This reverses the improvements plan's principle "anything new that could post without me defaults to held"
(`.plans/INITIAL-IMPROVEMENTS-PLAN.md` §1). SPEC §1 and §14 say so.

### Decided while planning (change any of these before Phase 2)
1. **Which harness and agent.** The repository's own default harness, agent, model, effort and context. A repository
   can name an autopilot harness and agent, for a cheaper first pass.
2. **Confidence floor: optional, off.** When it's set, findings below it aren't posted. They stay in the run, which waits
   in Ready to Post for the rest. Findings without a confidence count as above it.
3. **Head moved mid-run.** As today, the automatic post holds the run (Ready to Post, reason "The branch moved while
   it was reviewed"). Once the new content settles, a fresh autopilot run starts. When that one posts or holds, the
   stale held run is closed as **Superseded**. Its findings are not dismissed, so they can be raised again.
4. **Failures.** No automatic retry at the same content. The failure shows in Your Move as now. The next content change
   makes the pull request a candidate again. A failure counts against the daily cap when one is set.
5. **Automatic re-checks don't mark the new content reviewed.** A re-check says nothing about new code, so the pull
   request stays "Updated since your review", and its row adds what the re-check found ("2 fixed, 1 still present").
   A manual re-check behaves as today.
6. **Manual runs go first.** A headless run the owner starts goes ahead of queued autopilot runs. Running ones are never
   pre-empted.
7. **Risk order is a sort, the default in Your Move.** `PRSort` gains "Risk": worst open severity (waiting, held or
   posted and unresolved), then size, then age. Pull requests with no findings known follow those with findings.
8. **Name clash.** Copilot CLI has its own `--autopilot` flag. PR Patrol never passes it, and the docs say "PR Patrol
   autopilot" where it could be confused.

## Verified before planning (2026-12-08)

| Fact | Where |
|---|---|
| A headless run in `comment` post mode already posts on its own, and holds on triage, a moved head or any error | `PostingService.automatic` (`PostingService.swift:688`), `AppModel.postAutomatically` |
| Nothing records when a pull request's content last changed. `updatedAt` also moves on comments | `PRRecord`, `SyncEngine.fingerprint` (`SyncEngine.swift:266`) |
| The diff fingerprint already ignores rebases | `SyncEngine.swift:274-286` |
| `eligibleSince` is stored | `Records.swift:52` |
| Batch reviews are headless, triage by default, and skip pull requests with a session | `BatchReview` (`Recovery.swift:53`), `AppModel.reviewBatch` |
| Polling stops while locked, inactive or asleep | `PollInhibitor`, `SessionMonitor.swift` |
| Latest migration is `v12`. Contract is v4 | `StateStore.swift:208`, `PromptRenderer.swift:4` |
| A re-check run is a run with the `recheck` harness | `HarnessTemplate.recheckID` |

Agent permission flags, from the installed CLIs' `--help` and vendor docs, **not yet run in a PR Patrol review**:

| Tool (installed) | Classifier | Sandbox | Headless when it would ask |
|---|---|---|---|
| Claude Code 2.1.339 | `--permission-mode auto`, with `--permission-prompts none` | to find out in Phase 1 (settings `sandbox`, via `--settings`) | refused, the run continues ([permission modes](https://code.claude.com/docs/en/permission-modes.md)) |
| Copilot 1.0.122 | `--assisted-approval` with `--allow-all-tools` (the judge "takes precedence over --allow-all-tools when the judge engages") | `--sandbox` for one session, macOS 15+ (`copilot help sandbox`) | "denies tool requests that no allow rule (or `--assisted-approval`) approves" |
| Cursor 2026.12.04 | `--auto-review` ("a server classifier auto-runs safe tool calls and prompts for the rest"), no `--force` | `--sandbox enabled`, network blocked by default ([run modes](https://cursor.com/docs/agent/security/run-modes.md)) | rejected, not prompted ([headless](https://cursor.com/docs/cli/headless.md)) |
| Grok Build 2.0.13 | `--permission-mode auto` (listed, behaviour undocumented) | `--sandbox enabled` or a profile | unknown |

Every vendor calls its classifier probabilistic and not a security boundary. Deny rules still win in all four (Claude,
Copilot and Cursor per their docs or `--help`; Grok untested). Claude Code drops broad allow rules in auto mode and puts
sub-agents through the same classifier. Its classifier tokens are billed on API-key accounts.

## Design

### Settle clock
- `PRRecord.contentChangedAt`, set when a poll finds a new fingerprint for the pull request (migration v13). A rebase
  leaves the fingerprint unchanged and so doesn't touch it. A pull request seen for the first time, or carried over from
  before the migration, starts the clock when PR Patrol first fingerprints it. Its real last push isn't trusted: commit
  dates can be anything.
- **Settled** means `now - contentChangedAt >= settleHours`. Granularity is the poll interval: candidates are worked out
  at the end of every poll. No timer is needed.

### Candidates (`Autopilot.candidates`, pure, in `PRPatrolCore/Sync/Autopilot.swift`)
A pull request is a **review candidate** when every one of these holds:
- its repository has autopilot on, and it is open, eligible and not the user's own
- settled, not muted, snoozed or in a muted repository
- never reviewed (`lastReviewedFingerprint == nil`). A reviewed pull request that changed is a re-check candidate,
  below.
- no session, no queued or running run, no run with findings waiting or held
- no autopilot run already at this fingerprint (finished, failed or superseded). This is what stops retry loops.
- not approved by anyone at a head with this fingerprint
- the user has no pending review on it (posting would stop anyway, so the run isn't spent)

A **re-check candidate** passes the same checks, except that it has been reviewed and its fingerprint has changed since.
It also has at least one open PR Patrol thread.

Candidates are ordered oldest `eligibleSince` first, then started up to the remaining daily cap, if one is set. The rest
wait for the next poll. The day is the local calendar day, counted from `RunRecord.trigger == .autopilot` rows, so a
restart doesn't reset it.

### Runs
- `RunRecord.trigger`: `manual`, `sweep` or `autopilot` (migration v13; existing rows are `manual`). Shown in History,
  the Findings tab header and rows.
- `RunCoordinator.start` takes a priority. Autopilot runs queue behind manual ones (`admitWaiting` picks manual first).
- Mode is always headless. Permissions come from the autopilot permission layer (below). Post mode is `comment`, or held
  when the gate is on.
- The coordinator starts nothing itself: the app's poll handler calls `Autopilot.candidates` and then `runs.start`. This
  keeps the policy pure and testable, and keeps the coordinator a run engine.

### Posting and the gate
- `PostingService.automatic` gains the gate. A run triggered by autopilot (or sweep) whose repository has
  `autopilot.gate` on returns `.held(.gate)` instead of posting. The confidence floor marks findings below it as excluded
  in the run's triage, posts the rest, and leaves the run held for those.
- **Ready to Post holds generic items, not only runs**, so that proposal 4's drafted replies and post-fix-session
  resolutions can wait in the same queue later without a second design.
  - **Record.** A `heldPosts` table (migration v13), one row per thing waiting for the owner's click:
    - `id`, `prKey`
    - `kind`: only `review` this round. Proposal 4 adds `reply` and `resolution`.
    - `runId` (optional; a reply draft may come from elsewhere)
    - `reason`: `gate`, `confidenceFloor` or `headMoved`
    - the head it was made against
    - `status`: `waiting`, `posted`, `closed` or `superseded`
    - created and settled times
    
    The run keeps its own status. The row only says it is waiting and why.
  - **Kinds.** Each kind supplies three things through one small protocol in `PRPatrolCore/Posting/HeldPosts.swift`:
    - its row text
    - its preview
    - its post action, with a head check
    
    For `review` these are the existing preview and post paths. A new kind adds a conformance, not a new queue or view.
  - **Sidebar.** A Ready to Post entry under Your Move lists every waiting item with its reason. Each row has Post,
    which goes through the kind's preview. The list has **Post All**, which posts every waiting item whose head check
    passes. An item whose head has moved is left for the owner and says so.
  - **Life cycle.** Posting or closing the run settles its row. A later autopilot run supersedes it (Decided while
    planning, 3).
- Re-check replies and resolutions follow the same post-or-gate rule (`sendReplies` as today for `comment`). This round
  they are held as part of their run's `review` item, not as separate `reply` or `resolution` items.

### Safeguards, on every post (`CommentRenderer`)
- **Mentions.** `@login` and `@org/team` in agent prose get a zero-width space after the `@`, so they still read as
  written but don't notify. Code spans and fenced blocks are left as written, since GitHub doesn't notify from them.
- **Links.** Only https links survive. Others become their text. Images are dropped and their alt text kept.
- Preview shows what was changed ("2 mentions neutralised, 1 non-https link removed"), and so does the run's posting
  note.

### Permissions
- `PermissionMode.auto`, mapped per tool by the adapters as in the table above. Deny rules are passed as today. In a
  terminal session the tool's own prompting fallback applies.
- `PermissionsConfig.sandbox: Bool` (default `false`), overridable per repository. It maps to each tool's sandbox flag.
  A tool without one, or one that fails Phase 1, shows "Sandbox not available for <tool>" in Settings and Run Options
  and runs unsandboxed. It isn't refused.
- `autopilot.permissions`: a `PermissionsOverride` layered over the repository's, with `mode: auto` by default. So the
  global, then repository, then autopilot layers resolve as other permission settings do, and Run Options shows the
  source.
- A tool whose `auto` mapping fails verification in Phase 1 falls back to `standard` for that tool. Settings say so,
  and `docs/agent-cli-notes.md` records why.
- **Contract v5.** It adds two conditional sections:
  - *Refused commands* (in `auto` mode): "A safety check may refuse a command. Don't retry it in another form or work
    around it. Note in the summary what you couldn't run, and continue from the code."
  - *Sandbox* (when on): "Shell commands run in a sandbox: no network, writes only inside this worktree. Don't install
    dependencies or run builds or tests that download anything. If a command fails because of the sandbox, don't work
    around it. Say in the summary what you couldn't check, and review from the code."

### Your Move and rows
- `AttentionReason` gains:
  - `autopilotPosted(worst: Severity?, count: Int)` → "Autopilot posted 3 high" or "Autopilot: nothing found"
  - `readyToPost(worst:count:)` → "3 high ready to post"
  - `recheckedSinceReview(fixed:present:)` → "Updated since your review · re-check: 2 fixed, 1 still present"
- Autopilot findings are in Your Move until the owner opens the pull request (seen). After that, normal rules apply:
  threads awaiting the owner, approval and so on. An autopilot post doesn't by itself take the pull request off the
  owner's plate; it changes what the row says.
- **Sweep.** "Review N unreviewed", where N is the review candidates ignoring the settle rule and the cap:
  - in Your Move's header
  - in the menu-bar item
  - as an action on the digest notification
  
  It opens the batch sheet preselected with those candidates, with post mode from the autopilot setting. The settle rule
  is ignored because the owner is choosing.

### Configuration (SPEC §4, README)
```yaml
autopilot:                  # global defaults
  settleHours: 4
  dailyLimit: null          # no cap
  gate: false               # true: hold findings in Ready to Post
  confidenceFloor: null     # e.g. 0.5
  permissions: { mode: auto }
agents:
  permissions:
    sandbox: false          # new; any review
repositories:
  - name: org/repo
    autopilot:              # all optional; absent block = off
      enabled: true
      settleHours: 2
      gate: true
      harness: quick-pass
      agent: claude
      permissions: { sandbox: true }
```
Every key is optional with a default, so an existing `config.yaml` still loads. Each one gets a Settings control:
General → Autopilot, and Repositories → Autopilot.

### Notifications
- `autopilotPosted` (on) and `autopilotHeld` (on). Coalesced per repository per poll, as other events are.
- The digest after an unlock or wake carries "Review N unreviewed" when N > 0.

### Team-mode constraint
Autopilot rules live in configuration and its state in run records (`trigger`) and `heldPosts` rows, all self-contained and
serialisable, so the future backing service can take them over without reshaping (proposal 5).

## Phases
1. **Plan, spec and verification.**
   - This plan.
   - SPEC edits at outcome level: §1 (automatic reviews; the act-by-default note), §4, §7.4, §8.1, §10, §11, §12, §14
     (the reversal), §15 (remove "automatic review of new pull requests").
   - Baseline metrics from `state.sqlite`: time from eligible to first review, and the share of approved pull requests
     reviewed at their final head.
   - **Verify each tool's `auto` and sandbox flags on the sandbox repository** (`make verify-agents` and the gated
     `LiveAgentTests`): Claude, Copilot and Cursor at least. Record results in `docs/agent-cli-notes.md`.
2. **Settle clock and candidates.** Migration v13 (`contentChangedAt`, `RunRecord.trigger`, the `heldPosts` table),
   `Autopilot.candidates`, the configuration and its validation.
3. **Running.** The poll handler starts candidates, then manual-first queueing, the daily cap, superseding, re-checks
   that don't mark reviewed, and notifications.
4. **Posting.** The gate, the confidence floor, the held-post kinds protocol with its `review` kind, Ready to Post with Post All, and the safeguards in `CommentRenderer`
   with their preview note.
5. **Permissions.** `auto` mode and the sandbox switch in all four adapters, the autopilot permission layer, fallbacks,
   and contract v5.
6. **Interface.** Settings (General and Repositories), attention reasons and row lines, the Risk sort, the sweep
   (Your Move, menu bar, digest), the trigger in History and Findings.
7. **README, spec check, full test run, build, and a run of the app** against the sandbox repository with autopilot on
   and a 0.1h settle time.

At the end of each phase: `make build`, `make test`, commit and a short report. Merged into `main` locally at the end,
not pushed.

## Tests (Swift Testing, `PRPatrolCoreTests`)
- **Settle clock.** A new fingerprint moves `contentChangedAt`. A rebase doesn't. A comment doesn't. First sight starts
  it.
- **Candidates.** Every exclusion above, each in its own test:
  - own pull requests
  - not yet settled
  - muted or snoozed
  - session or waiting run
  - an autopilot run at this fingerprint
  - approved at this content
  - pending review
  
  Plus oldest-first ordering, the cap counting today's autopilot runs only, re-check only with open PR Patrol threads,
  and the backlog included on enable.
- **Queue.** A manual run overtakes queued autopilot runs, and a running one isn't touched.
- **Posting.**
  - Gate on holds. Gate off posts.
  - The floor posts the rest and holds the run.
  - A moved head holds, then a later run supersedes the held one without dismissing its findings.
- **Held posts.**
  - A held run gets one waiting row with its reason. Posting or closing the run settles it.
  - Post All skips an item whose head moved.
  - A second kind in a test target appears in the same list through the protocol alone.
- **Re-check.** An automatic re-check leaves the pull request "updated since review".
- **Safeguards.**
  - Mentions neutralised in prose and left alone in code.
  - Team mentions handled, and email addresses untouched.
  - Non-https links and images removed.
  - Applied on manual posts too.
- **Adapters.** The `auto` and sandbox arguments per tool and mode, deny rules still passed, and the fallback to
  standard for an unverified tool.
- **Config.** Defaults, the precedence of the autopilot, repository and global layers, and unknown-key errors.
- **Contract v5.** Its sections appear only when they apply.

## Risks
- **Classifiers are probabilistic** and the vendors say so. The real boundaries are still:
  - the deny list
  - the scrubbed environment
  - PR Patrol being the only writer to GitHub
  
  A dedicated macOS user remains the next security step (SPEC §15).
- **Unattended text goes out under the owner's name.** The safeguards limit the reach: no pings, no odd links. Wording
  is still the agent's. The gate exists for repositories where that matters.
- **Spend.** With no cap, the backlog on enabling a busy repository is drained at `maxConcurrent`. The enable dialog
  says how many reviews that is ("Autopilot will review 14 pull requests now").
- **Sandbox breakage.** It's off by default. When it's on, the contract steers the agent away from network and builds,
  and a review that couldn't check something says so in its summary.
- **Locked screen.** Autopilot doesn't act while locked (owner's choice), so overnight pickup depends on the Mac being
  unlocked or on the morning's first poll. The latency metric will show whether to revisit this.

## Verification: how we'd know it worked
Compare with the Phase 1 baseline after two weeks:
- time from eligible to first review
- the share of approved pull requests reviewed at their final head
- how many autopilot findings were dismissed or closed with "Nothing to Post", against manual runs, as a noise check
  ahead of proposal 3

## Not in this round
- Full automatic re-review of new code after a push (owner chose re-check only), and passing the inter-diff (proposal 4).
- Polling while locked.
- Autopilot on the user's own pull requests.
- Pushback adjudication, reply drafts, Change Brief (proposals 2 and 4), house standards (3) and team mode (5).
- Running sessions as a dedicated macOS user.
