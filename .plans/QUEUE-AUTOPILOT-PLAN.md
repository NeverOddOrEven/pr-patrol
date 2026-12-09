# PR Patrol — Queue Autopilot

Status: **Phase 1 done 2026-12-08 (spec, baseline, flag verification); Phase 2 next, after the owner reviews the findings below.** Built before proposals 2–4 are planned (owner, 2026-12-08):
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
- **Sweep follows autopilot.** "Review N unreviewed" runs autopilot's reviews early: headless, in every watched
  repository, posting or held as each repository's gate says (Decided after the Phase 1 review, 5 and 6).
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

### Decided after the Phase 1 review (2026-12-09, with the owner)
1. **Autopilot never loosens permissions.** An automatic review runs the tighter of the mode autopilot asks for and
   the mode a review the owner starts would get in that repository, ordered restricted, `auto`, standard, allow-all.
   A restricted repository (or a global restricted) stays restricted. Standard and allow-all become `auto`.
2. **The autopilot permission layer holds only the mode and the sandbox switch.** It can turn Sandbox commands on,
   never off. Folders, websites and the allowed and denied commands always come from the repository and global
   settings. Any other key under `autopilot.permissions` is an unknown-key error.
3. **A scratch folder for every sandboxed review**, autopilot or not. PR Patrol makes one per run, points `TMPDIR` at
   it, allows writes there where the tool's sandbox takes a path, tells the agent in the contract to use `$TMPDIR`,
   and removes it when the run ends. The shared per-user temp folder and `/tmp` are not opened.
4. **Ready to Post holds any automatic post that was stopped**, whoever started the run. Two reasons are added: the
   owner's pending review, and a failed post with GitHub's words kept. Triage runs and attended runs waiting for
   confirmation are not rows. Some rows post on their own once the obstacle has passed (Posting and the gate, below).
5. **A sweep is headless**, an exception to "every review the owner starts is attended" (SPEC §14). A running
   headless review gains **Take Over**, and Copilot's headless view is cut down to match the other tools'.
6. **A sweep covers every watched repository**, whether or not autopilot is on there. A repository with no autopilot
   settings of its own uses the global ones.
7. **An Autopilot entry under Activity** shows running automatic reviews, the ones waiting for a place, and the ones
   up next with a countdown. The countdown is true: a timer polls the repository when a settle time ends.
8. **Keeping state across a quit or crash was done first, in its own round** (2026-12-09, `PERSIST-STATE-PLAN.md`), because
   it changes `failInterruptedRuns`, `PostingService.post`, the run queue and the posting note, which Phases 3 and 4
   rewrite. Everything new here is driven from the database: `heldPosts` rows, their retry times, and the settle clock.
   What that round left for this one, each of which Phase 3 or 4 must do:
   - **Interrupted is not failed.** A run a quit or crash cut short is `RunStatus.interrupted`. The candidate rule's
     "autopilot run at this fingerprint (finished, failed or superseded)" does not include it, so the pull request is a
     candidate again at the next poll. The daily cap, which counts `trigger == .autopilot` rows, must skip
     `interrupted` rows. To keep a crash loop from spending without end, stop retrying a fingerprint after two
     interrupted automatic runs (proposed here, for the owner to confirm).
   - **Put queued runs back at start (Phase 3).** A headless run that was waiting for a place when PR Patrol quit is
     marked `interrupted` today. Phase 3 puts those, autopilot's and a sweep's, back in their original order (by
     `startedAt`, manual ones first) before it works out the first candidates, and never starts more than the daily
     cap allows.
   - **Already available:** the session id and reported model are recorded as soon as the tool says them (Take Over),
     and `findings.json` and `brief.json` are copied into the run folder when they arrive (the "re-check: 2 fixed, 1
     still present" row text).
   - **Held posts and the run's posting note.** Every outcome of a post is kept on the run (`postNote`). A `heldPosts`
     row for the same outcome replaces the note rather than repeating it.
   - **A post cut short** is found at the next start and never sent again on its own; a held row that posts on its own
     goes through the same journaled `PostingService.post`, so a crash in the middle of an automatic post is recovered
     the same way.

## Verified before planning (2026-12-08)

| Fact | Where |
|---|---|
| A headless run in `comment` post mode already posts on its own, and holds on triage, a moved head or any error | `PostingService.automatic` (`PostingService.swift:688`), `AppModel.postAutomatically` |
| Nothing records when a pull request's content last changed. `updatedAt` also moves on comments | `PRRecord`, `SyncEngine.fingerprint` (`SyncEngine.swift:266`) |
| The diff fingerprint already ignores rebases | `SyncEngine.swift:274-286` |
| `eligibleSince` is stored | `Records.swift:52` |
| Batch reviews open a terminal each (attended), triage by default, and skip pull requests with a session | `BatchReview` (`Recovery.swift:53`), `AppModel.reviewBatch` |
| Polling stops while locked, inactive or asleep | `PollInhibitor`, `SessionMonitor.swift` |
| Latest migration is `v12`. Contract is v4 | `StateStore.swift:208`, `PromptRenderer.swift:4` |
| A re-check run is a run with the `recheck` harness | `HarnessTemplate.recheckID` |

Agent permission flags, **verified 2026-12-08** against `--help`, vendor docs, an injection-style probe and a real
headless review of the sandbox repository each (details, quotes and sources in `docs/agent-cli-notes.md`):

| Tool (installed) | Classifier (`auto`) | Sandbox | Headless when it refuses | Decision |
|---|---|---|---|---|
| Claude Code 2.1.339 | `--permission-mode auto --permission-prompts none`; deny rules hold | `--settings` with `sandbox.enabled`, `allowUnsandboxedCommands: false`, `failIfUnavailable: true` and `network.deniedDomains: ["*"]` (without the last, network stays open) | refused, reported as `permission_denied` with `decision_reason_type: "classifier"`; the run continues | **keeps `auto`**; sandbox complete (writes also allowed in per-user temp folders) |
| Copilot 1.0.122 | `--allow-all-tools --assisted-approval`; deny rules hold. Headless only: an interactive session refuses to start with it | `--sandbox`: writes outside the worktree blocked; **network stays open** (only `sandbox.userPolicy.network.allowOutbound: false` in the user's `settings.json` closes it) | refused, a failed tool call ("no interactive user response was available"); the run continues | **keeps `auto`** headless; a terminal session gets standard prompting. Sandbox is **filesystem only** |
| Cursor 2026.12.04 | `--auto-review` (refused with `--force`). **Drops `.cursor/cli.json` deny rules** (`curl` ran, twice); refusals don't appear in the stream | `--sandbox enabled`: complete, but **only with `--auto-review`**; with `--force` it does nothing | refused silently (a tool call that never completes); the run continues | **falls back to standard**, except with Sandbox commands on, where it runs `--auto-review --sandbox enabled` (deny rules held there). Standard + sandbox: not available |
| Grok Build 2.0.13 | `--permission-mode auto` (in `--help`); not signed in, never run | `--sandbox <profile>` or `enabled` (in `--help`); docs say `read-only` and `strict` are a no-op on macOS | unknown | **unverified: standard**, sandbox not available |

Every vendor calls its classifier probabilistic and not a security boundary. Claude Code drops broad allow rules in auto
mode and puts sub-agents through the same classifier; its classifier requests go to Sonnet 5 and count toward token
usage on Enterprise plans. Copilot's judge costs about 0.1 AI credits a request. In every probe the classifier let
through what the prompt asked for and refused what only a file asked for, which is the case that matters here; the
models also often declined on their own first.

## Design

### Settle clock
- `PRRecord.contentChangedAt`, set when a poll finds a new fingerprint for the pull request (migration v13). A rebase
  leaves the fingerprint unchanged and so doesn't touch it. A pull request seen for the first time, or carried over from
  before the migration, starts the clock when PR Patrol first fingerprints it. Its real last push isn't trusted: commit
  dates can be anything.
- **Settled** means `now - contentChangedAt >= settleHours`. Candidates are worked out at the end of every poll.
- **Settle timer.** So that the Autopilot entry's countdown is true, the app also sets a timer for the earliest
  `contentChangedAt + settleHours` among pull requests that would otherwise be candidates. When it fires, the app polls
  just that repository (the path used after PR Patrol's own changes), and the poll's end works out candidates as
  usual. Nothing is started from the timer itself, so a review never starts on content older than a poll. The timer
  doesn't fire while polling is paused; the catch-up poll after an unlock or wake covers it. It is rebuilt from the
  database at startup.

### Candidates (`Autopilot.candidates`, pure, in `PRPatrolCore/Sync/Autopilot.swift`)
A pull request is a **review candidate** when every one of these holds:
- its repository has autopilot on, and it is open, eligible and not the user's own
- settled, not muted, snoozed or in a muted repository

  A sweep uses the same function with three checks waived: autopilot on, settled, and the daily cap.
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
    - `reason`: `gate`, `confidenceFloor`, `headMoved`, `pendingReview`, `postFailed` or `approvedSince`
    - `detail` (optional): GitHub's words for a failed post
    - `retryUntil` (optional): set while the row will post on its own; empty means it waits for a click
    - `lastTriedAt` (optional)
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
  - **Which runs get a row.** Any run whose post would have happened on its own and didn't, whoever started it. Of
    today's `.held` results from `PostingService.automatic`, the error path becomes a row; "no findings", triage and
    "waiting for you to post" do not.
  - **Rows that post on their own.** Worked out after each poll of the row's repository, from the rows alone, so a
    restart loses nothing:
    - `pendingReview`: once the poll shows the owner's pending review gone, it posts. If the head moved it becomes
      `headMoved`. If anyone, the owner included, has approved the pull request at this content, it becomes
      `approvedSince`. Both wait for a click.
    - `postFailed` from a failure that can pass (a 5xx, a primary or secondary rate limit, a network error): tried
      again after each poll, or once the rate limit resets, until `retryUntil`, 24 hours after the first failure. Then
      it waits for a click and says so. The poll before each try reads back anything that did land, so nothing is
      sent twice.
    - `postFailed` from anything else (sign-in expired, no access, a payload rejected after the existing body-only
      retry), and `gate`, `confidenceFloor`, `headMoved` and `approvedSince`: a click, always.
  - **The mark.** A row with `retryUntil` set shows that it will post on its own, why it hasn't yet, and when it is
    next tried. Post and Post All still post it at once; Post All leaves a row a pending review still blocks.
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
  terminal session the tool's own prompting fallback applies (for Copilot: no `--assisted-approval`, which refuses to
  start interactively).
- `PermissionsConfig.sandbox: Bool` (default `false`), overridable per repository. It maps to each tool's sandbox flag.
  A tool without one, or one that fails Phase 1, shows "Sandbox not available for <tool>" in Settings and Run Options
  and runs unsandboxed. It isn't refused. Copilot's shows "network not blocked", and the contract's sandbox section
  then leaves network out for it. Cursor's needs `auto`, so under standard it is "not available".
- `autopilot.permissions`: its own small type holding `mode` (default `auto`) and `sandbox`, not a
  `PermissionsOverride`. The repository's autopilot value comes before the global one. The result is then capped
  (`Permissions.forAutomaticReview`, pure): the mode is the tighter of it and the mode a manual review of the
  repository resolves to, ordered restricted, `auto`, standard, allow-all, and `sandbox` is on if either has it on.
  Every list comes from the repository and global layers. Settings and Run Options show the source and say when the
  cap applied ("restricted, the repository's; autopilot asked for auto").
- **Scratch folder.** With Sandbox commands on, each run gets `<run folder>/scratch`, removed when the run ends. The
  launch sets `TMPDIR` to its real path (no `/var` or `/tmp` symlink in it, since sandbox rules match real paths) and
  adds it to the sandbox's writable paths where the tool takes them. Phase 5 records per tool whether it does.
- A tool whose `auto` mapping fails verification in Phase 1 falls back to `standard` for that tool. Settings say so,
  and `docs/agent-cli-notes.md` records why. After Phase 1 that is Cursor without the sandbox, and Grok Build.
- Refusal counting: Claude's `permission_denied` events (classifier or rule) and Copilot's two failure texts can be
  counted; Cursor's classifier refusals can't, so its run shows rule denials only.
- **Contract v5.** It adds two conditional sections:
  - *Refused commands* (in `auto` mode): "A safety check may refuse a command. Don't retry it in another form or work
    around it. Note in the summary what you couldn't run, and continue from the code."
  - *Sandbox* (when on): "Shell commands run in a sandbox: no network, writes only inside this worktree and in
    `$TMPDIR`, which is a scratch folder for this review. Put temporary files there, never in `/tmp`. Don't install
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
  
  N counts every watched repository, whether or not autopilot is on there. It opens a sweep sheet that lists those
  pull requests by repository and says what happens to each repository's findings: posted, or Ready to Post where its
  gate or the global one is on. The settle rule is ignored because the owner is choosing.
  - Sweep reviews don't go through `BatchReview`, which opens terminals. They are headless runs with
    `trigger: sweep`, started through the same path as autopilot's and queued under `maxConcurrent`, each with its
    repository's autopilot harness, agent and permissions, or the global autopilot settings where it has none.
- **Autopilot entry** (sidebar, under Activity), in three groups:
  - *Reviewing now*: running runs whose trigger is `autopilot` or `sweep`, each with Show, Take Over and Cancel.
  - *Waiting for a place*, in queue order.
  - *Up next*: candidates but for the settle time, each with a countdown to `contentChangedAt + settleHours`
    ("Reviews in 00:02:01"). One whose time has passed says why it hasn't started: no free place and how many are
    ahead, the daily limit, the screen locked or polling paused.
  
  Its header carries "Review N unreviewed".
- **Take Over.** On a running headless review whose session id is known: cancel the process, then continue the same
  conversation in a terminal through the existing Continue in Terminal path. The run then counts as attended
  (`beforeResume` is set), so it posts by `interactivePost`. Disabled, with the reason, until the tool has given a
  session id.
- **Copilot's headless view.** `CopilotAdapter.consume` shows its `assistant.message` text and one line for each tool
  call, as `StreamJSON` does for the other tools, in place of every `content`, `text`, `message` and `result` string in
  the stream. It needs a captured Copilot stream as a fixture.

### Configuration (SPEC §4, README)
```yaml
autopilot:                  # global defaults
  settleHours: 4
  dailyLimit: null          # no cap
  gate: false               # true: hold findings in Ready to Post
  confidenceFloor: null     # e.g. 0.5
  permissions: { mode: auto }   # only mode and sandbox; never looser than the repository's own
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

## Phase 1 results (2026-12-08)

### Baseline
Read-only queries of `~/PRPatrol/state.sqlite` (schema at migration v9; the database's timestamp was unchanged after
reading). The queries are below so they can be run again on the machine that has real data.

| Metric | Result here |
|---|---|
| Time from eligible to first review, others' pull requests | **no data**: the database holds only `pr-patrol-sandbox`, whose 3 pull requests are all the owner's own |
| The same, own pull requests included (for scale only) | #2 0.7 h; #1 and #3 not reviewed after 25 h (but #1 was reviewed on GitHub on 2026-12-04, before `eligibleSince` was first stamped on 2026-12-07 17:27 UTC) |
| Share of approved pull requests reviewed at their final content | **no data**: no approved pull requests (0 of 0) |

So there is no baseline on this machine. The two-week comparison needs these queries run on the work machine first,
before autopilot is turned on there:

```sql
-- Hours from eligible to the first review that counts as reviewed (posted, nothing to post, or empty), or still waiting.
-- A pull request closed without a review stops counting when it closed. Runs posted before `closedAs` existed
-- (migration v5) have only the `posted` status.
select repo, number, state, eligibleSince, firstReview,
       round((julianday(coalesce(firstReview, closedAt, 'now')) - julianday(eligibleSince)) * 24, 1) as hours
from (select p.*, (select min(r.endedAt) from runs r where r.prKey = p.key
                   and (r.closedAs is not null or r.status = 'posted')
                   and r.endedAt >= p.eligibleSince) as firstReview
      from prs p where p.isMine = 0 and p.eligibleSince is not null)
order by eligibleSince;
-- Approved pull requests (anyone's approval or GitHub's decision) and how many were reviewed at their final content.
select count(*) as approved,
       sum(lastReviewedFingerprint is not null and lastReviewedFingerprint = diffFingerprint) as reviewedAtFinalContent
from prs where isMine = 0 and (reviewDecision = 'APPROVED' or exists (
  select 1 from json_each(json_extract(detail, '$.reviews')) where json_extract(value, '$.state') = 'APPROVED'));
```
Open with `sqlite3 "file:$HOME/PRPatrol/state.sqlite?mode=ro"`. Caveats: `eligibleSince` is first stamped when an
upgraded app first polls, so older pull requests start late; reviews submitted on GitHub without PR Patrol aren't
counted.

### Findings that bear on "Decided while planning"
- **1 (harness and agent).** Cursor is the default agent (SPEC §14), and its `auto` falls back to standard, so autopilot
  on a repository using the defaults runs with every command allowed and no classifier, unless Sandbox commands is on.
  Either name Claude or Copilot as the autopilot agent, turn the sandbox on for those repositories, or accept standard.
- **Owner's permissions decision** ("network off, writes only in the worktree"): true for Claude (with the
  `deniedDomains` setting) and for Cursor under `--auto-review`; Copilot's per-run sandbox can't block network without
  editing the user's Copilot settings, which PR Patrol doesn't do. And Cursor's sandbox works only with `--auto-review`.
- **"Deny rules still win in all four"** (stated above before Phase 1) was wrong for Cursor's `--auto-review`.
- **Budget, no cap by default.** Each classifier check costs: Copilot about 0.1 AI credits a request; Claude's checks count
  toward token usage (its docs name Enterprise plans). A review makes several such checks. Worth a look against the no-cap default.
- **Verification plan.** There is no baseline yet (above); the two-week comparison depends on taking one on the work
  machine first.

## Phases
1. **Plan, spec and verification.** Done 2026-12-08.
   - This plan.
   - SPEC edits at outcome level: §1 (automatic reviews; the act-by-default note), §4, §7.4, §8.1, §10, §11, §12, §14
     (the reversal), §15 (remove "automatic review of new pull requests").
   - Baseline metrics from `state.sqlite`: time from eligible to first review, and the share of approved pull requests
     reviewed at their final head.
   - **Verify each tool's `auto` and sandbox flags on the sandbox repository** (`make verify-agents` and the gated
     `LiveAgentTests`): Claude, Copilot and Cursor at least. Record results in `docs/agent-cli-notes.md`.
2. **Settle clock and candidates.** Migration v13 (`contentChangedAt`, `RunRecord.trigger`; the `heldPosts` table already
   exists, as v16, and holds only `splitProposal`, so Phase 4 extends it; v19 to v22 are taken by the persist-state round),
   `Autopilot.candidates`, the configuration and its validation. `interrupted` stays out of the rule's list of runs that
   count as an attempt at a fingerprint (item 8), with a test.
3. **Running.** The poll handler starts candidates, then manual-first queueing, the daily cap, superseding, re-checks
   that don't mark reviewed, and notifications. **And surviving a restart (item 8), which is part of this phase, not a
   follow-up:**
   - At start, headless runs that were waiting for a place when PR Patrol quit (autopilot's and a sweep's) are put back
     in their original order, manual first, before the first candidates are worked out, and within the daily cap.
   - `failInterruptedRuns` turns a queued run and a running one into the same `interrupted`, which loses the one fact
     this needs: a queued run started nothing and is safe to start again, while a running one spent tokens and may have
     findings (kept on arrival). Keep that fact, as a column or a pass that runs first, before this phase queues anything.
   - The daily cap skips `interrupted` rows.
   - **Needs the owner's answer first:** stop retrying a fingerprint after two interrupted automatic runs, so a crash
     loop can't spend without end? If not, say what bounds it.
4. **Posting.** The gate, the confidence floor, the held-post kinds protocol with its `review` kind, Ready to Post with Post All, and the safeguards in `CommentRenderer`
   with their preview note. The two added reasons, rows that post on their own after a poll, and their mark. Automatic
   posts and the retries of held rows go through the journaled `PostingService.post`, and `recoverInterruptedPosts` runs
   at start before any retry, so a crash in the middle of an automatic post is recovered and never sent twice.
5. **Permissions.** `auto` mode and the sandbox switch in all four adapters, the autopilot permission layer with its
   cap, the scratch folder, fallbacks, and contract v5.
6. **Interface.** Settings (General and Repositories), attention reasons and row lines, the Risk sort, the sweep
   (its sheet and headless runs; Your Move, menu bar, digest), the Autopilot entry with the settle timer, Take Over,
   Copilot's headless view, the trigger in History and Findings.
7. **README, spec check, full test run, build, and a run of the app** against the sandbox repository with autopilot on
   and a 0.1h settle time. It includes a crash run with `CrashProbe` (README), extended as needed: kill PR Patrol with
   automatic runs waiting and one running, start it again, and check that the waiting ones come back in order, the
   running one is `interrupted` with its findings kept, nothing posts twice, and the settle timer is rebuilt from
   `contentChangedAt`.

At the end of each phase: `make build`, `make test`, commit and a short report. The report names any state the phase
added that lives only in memory, and says why that is safe to lose on a quit or crash; otherwise it goes in the database. Merged into `main` locally at the end,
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
- **Restart.** Each with a fresh `StateStore` and coordinator on the same database:
  - Queued runs come back in their original order, manual first, and a run that was running does not.
  - The daily cap holds across the restart, and skips `interrupted` rows.
  - An `interrupted` run leaves its pull request a candidate at that fingerprint; after two (if the owner agrees to the
    limit) it does not.
  - The settle timer's next fire time is the same after the restart.
  - A crash during an automatic post is recovered at start, and the held row's retry does not send it again.
- **Posting.**
  - Gate on holds. Gate off posts.
  - The floor posts the rest and holds the run.
  - A moved head holds, then a later run supersedes the held one without dismissing its findings.
- **Held posts.**
  - A held run gets one waiting row with its reason. Posting or closing the run settles it.
  - Post All skips an item whose head moved, and one a pending review still blocks.
  - A failed post and a pending review each make a row, for a run of any trigger. Triage and attended-confirm don't.
  - A pending-review row posts after the poll that shows the review gone. It turns into `headMoved` or
    `approvedSince` instead when those hold.
  - A passing failure is retried after each poll until `retryUntil`, then waits. Any other failure waits at once.
  - Retry state is read from the rows, so a fresh `StateStore` on the same database carries on.
  - A second kind in a test target appears in the same list through the protocol alone.
- **Re-check.** An automatic re-check leaves the pull request "updated since review".
- **Safeguards.**
  - Mentions neutralised in prose and left alone in code.
  - Team mentions handled, and email addresses untouched.
  - Non-https links and images removed.
  - Applied on manual posts too.
- **Adapters.** The `auto` and sandbox arguments per tool and mode, deny rules still passed, and the fallback to
  standard for an unverified tool.
- **Config.** Defaults, the precedence of the autopilot, repository and global layers, and unknown-key errors
  (a list under `autopilot.permissions` is one).
- **Permission cap.** Every pair of asked-for mode and repository mode gives the tighter. A global restricted holds.
  Autopilot can turn the sandbox on and can't turn it off.
- **Scratch folder.** Made only with the sandbox on, `TMPDIR` set to its real path, removed at the end of the run.
- **Sweep.** It counts repositories with autopilot off, ignores the settle time and the cap, starts headless runs with
  the `sweep` trigger, and holds where a gate is on.
- **Settle timer.** The next fire time is the earliest settle time among would-be candidates. Firing asks for a poll
  and starts nothing.
- **Take Over.** Refused without a session id. Afterwards the run counts as attended.
- **Copilot's view.** A recorded stream gives its messages and one line per tool call, and nothing else.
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
