# PR Patrol — Improvements Plan

Status: **approved 2026-12-06; Phases 1–8 and work item C done (tests 203 → 332, 38 → 68 suites). Owner weighed in 2026-12-07 and the remainder is done (see "Weigh-in" at the end of §9); the owner triggers the review.** Written 2026-12-06 against `dd9ae40` on `build`.

This file replaces `IMPROVEMENTS.md` (the brief), which was deleted once this plan carried everything in it. Every requirement, rule and "done when" from the brief is below, so this is the only document to re-read on resume or after context compaction. `SPEC.md` is back at the repository root (moved out of `.plans/archive/` on 2026-12-06, see D8).

## Scope changes after approval (2026-12-06)

- **Run unattended through Phase 8**, then a single report of what needs the user's input. They weigh in, the remainder is completed, and they trigger the Fable 5.2 review themselves. **The review is never started from here.** The earlier "stop after each phase" rule is lifted for this round only; commit and record the report in the plan after each phase.
- **First-class support for Cursor, Copilot and Claude.** Cursor's CLI is now Grok Build, which the adapter currently refuses. Work item **C** (below, before Phase 2) adds support for it, keeping `cursor-agent` as a legacy flavour. Neither CLI is installed, so both stay unverified-locally and every flag is sourced from documentation and recorded in `docs/agent-cli-notes.md`.
- **Live repository:** `NeverOddOrEven/pr-patrol-sandbox` (private, "Throwaway test repository for PR Patrol") is the sandbox, authorised for live writes. Used for Phase 5 and anywhere a mock can't answer. Nothing is written to any other repository.

## 0. Contents

1. Standing rules
2. What was verified before planning
3. Decisions to confirm (§6 of the brief, plus new ones), each with a recommendation
4. Cross-cutting design choices
5. Phases 1–8
6. Migrations, config keys and contract changes at a glance
7. Risks
8. Phase report template

## 1. Standing rules

### How we work
- **Plan first, then wait for go-ahead** (this document is that plan).
- **Phases, in order.** At the end of each: `make build`, `make test`, commit, short report. Then stop and wait, unless told to run through unattended. The old "Unattended build" memory covered the original build only; it does not apply here.
- **Branch.** Start `improvements` from `build` (which is ahead of `main`). The first commit on it is this plan. (The brief was never tracked, so deleting it isn't a git change.) Push only when asked.
- **Never guess CLI flags or API shapes.** Check `--help` output or official docs, and record source and date in `docs/agent-cli-notes.md`. Cursor and Copilot CLIs are not installed: their facts come from official docs and are marked unverified. Claude Code is installed.
- **Ask before adding any dependency.** None are planned.
- **Keep the documents true.** A phase that changes behaviour the spec describes (§4 config, §7.2 contract, §10 notifications, §11 UI, §12 state) updates those sections in the same commit. `README.md` is updated when setup, configuration or the security model changes.
- **Spec-writing rule: functional outcomes only.** `SPEC.md` says what the app does and what the user can rely on, in a sentence or two per behaviour. It does not record how: no symbol names, file paths, query fields, migration numbers or test names. Those live in the code, this plan, and `docs/agent-cli-notes.md` (CLI facts). Where the existing spec is already more detailed than that, leave it alone unless a phase changes the behaviour; then replace the detail with the outcome rather than adding to it. A phase's spec edit should usually be a few lines, and a new feature gets at most one short subsection.
- **Live GitHub writes go only to the private sandbox repository, and only after asking.** Everything else runs against `GitHubClient` mocks.

### Principles that decide close calls
1. Nothing becomes a required step. ⌘↩ still starts a review with the defaults and no sheet.
2. No surprises. Anything new that could post without me defaults to held.
3. Derive, don't ask. Prefer state worked out from stored data over flags I maintain.
4. Say what was done on my behalf. When PR Patrol removes, skips, holds or substitutes something, show it where I would look, in plain words.

### Out of scope
SPEC §16 stretch features other than the parts described here (no automatic review starts, no agent-drafted replies, no inter-diff to harnesses); fix cycles and any commit or push to a PR branch; new dependencies.

Items from this section not built: see .plans/DEFERRED.md. The other items were built later (automatic reviews by Queue Autopilot, drafted answers and the inter-diff by Closed-loop, fix sessions by Fix sessions; House Standards, the one stretch feature left, is in `.plans/HOUSE-STANDARDS-PLAN.md`) or were limits of this round (new dependencies).

### Rules for every item
**Security**
- PR content is untrusted. Anything read from a PR's head, or from a file the PR can change, is shown as plain text: no Markdown, links or images. `SafeMarkdown` (HTTPS links only) is for the agent's own prose only.
- Check a file's size before reading it (`MirrorManager.lineLimit`, the sanitizer's `sizeLimit`).
- No PR-derived string builds a shell command or chooses a filesystem path without a containment check. Processes take argument arrays.
- `AgentConfigSanitizer` is a security boundary. Every change comes with tests, including case-folded and nested paths, and no change may let a PR's version of a file reach the worktree.
- Read from a mirror through `mirrors.exclusively` and `restoreConfiguration`, as `MirrorManager.lines(of:at:in:)` does. Agents can write the mirror's config.
- Anything new saved under `runs/` goes through `Redactor`, as `RunArtifacts.capture` does. Tokens and the agent's environment values are never saved.

**Concurrency and UI**
- No `NSAlert.runModal()` from polling or other async paths. Dialogs are driven by state and presented by the window (`closedSession` in `AppModel+Sessions.swift`, its dialog in `MainView.swift`).
- `RunCoordinator` is a re-entrant actor: re-read state after any `await` before acting on it. Don't hold a headless slot across slow work.
- Logic goes in `PRPatrolCore` as testable functions; views stay thin. The app target has no tests.

**State and config**
- Latest migration is `v4`. New ones go after it; never edit an existing one. Nested values are JSON text columns (`RunRecord.beforeResume` shows how).
- New config keys are optional with defaults, so an existing `config.yaml` still loads. Each gets a spec §4 line and a Settings control.

**Testing**
- `make build` and `make test`. **Baseline confirmed today: 203 tests in 38 suites, all passing** (matches the brief). Record the count again at the start of Phase 1 and keep it green.
- Swift Testing, named as sentences about behaviour. Each new behaviour gets a test that fails without it.
- Each report says what was exercised with `make run` and what was only compiled.

## 2. What was verified before planning

Read in full: the original spec, `README.md`, `docs/agent-cli-notes.md`, and `IMPROVEMENTS.md`. Read in code: `PRPatrolCore/Sync/PRPresentation.swift`, `NotificationPlanner.swift`, `SyncEngine.swift` (fingerprint step), `Git/AgentConfigSanitizer.swift`, `WorktreeManager.prepare`, `Runs/RunCoordinator.swift` (`prepare`, `markReviewed`, `received`, `finish`), `Runs/RunTypes.swift`, `State/Records.swift`, `State/StateStore.swift` (migrations, `commit`), `Posting/PostingPlanner.swift` (skip rules), `PostingService.swift` (grep), and the relevant `AppModel` and `FindingsTab` lines.

Brief's "Today" claims that I confirmed in code:

| Claim | Where |
|---|---|
| `PRChip.of` looks only at the latest run | `PRPresentation.swift:30-46` |
| `markReviewed` runs when an interactive `findings.json` first validates, and when a headless run ends with findings | `RunCoordinator.swift:403, 613` |
| `NotificationPlanner.wants` maps `reviewSubmitted` and `newFeedback` to `threadReply` | `NotificationPlanner.swift:18` |
| Coalesced notification opens only the first PR (`prKey: first.pr.key`) | `NotificationPlanner.swift:58` |
| Sanitizer removes every classified head path, then writes back base copies of `.instructions` files, skipping files over 2 MB and escaping symlinks silently; `altered` is local and discarded | `AgentConfigSanitizer.swift:91-128` |
| `PromptRenderer.Parameters.sample` and `contractVersion = 1` exist | `PromptRenderer.swift` |
| Triage checkboxes and Edit only appear when `run.postMode == .triage` | `FindingsTab.swift:162-165` |
| Planner's skip reasons: `alreadyPosted`, `duplicate`, `dismissed` (threads resolved by someone else, quote unchanged), `triagedOut` | `PostingPlanner.swift:253-258` |
| `PRRecord.reviewDecision` is stored; nothing reads it | `Records.swift:40` |
| Latest migration is `v4` | `StateStore.swift:118` |

Things the brief did not know, found while reading:

1. **`SPEC.md` had been archived.** Commit `dd9ae40` moved it to `.plans/archive/ORIGINAL-SPEC.md`, while the brief, `README.md` and `docs/agent-cli-notes.md` still pointed at `SPEC.md`. It has been moved back to the root (staged rename, not yet committed), so those references are true again. See D8.
2. **`lastReviewedFingerprint` drives the "updated" event.** `SyncEngine.swift:189` uses `record.lastReviewedFingerprint ?? record.lastSeenFingerprint` as the baseline for raising `updated`. Changing when `markReviewed` fires (§4.1a) changes this baseline. See Phase 1.
3. **`StateStore.commit` preserves `lastReviewedSha` and `lastReviewedFingerprint` from the stored row**, so a poll can't clobber a run that finishes mid-poll. Moving the write to post time keeps this working, but whatever writes at post time must write the run's own head and fingerprint, not the PR's current ones.
4. **The session fingerprint is in memory only** (`sessions[prKey]?.fingerprint`). A headless run that is posted later has no fingerprint to hand. The run needs to carry it (migration `v5`).
5. **The Cursor finding the brief says is unchecked is already recorded** in `docs/agent-cli-notes.md` (docs redirect to `docs.grok.com`, a `grok` CLI, the adapter refuses a Grok Build binary). Phase 1 re-checks it and decides whether anything has changed; it doesn't start from nothing.
6. Two harness templates exist (`reconcile`, `single`), so "a third shipped harness" in §4.6 is consistent.
7. `MirrorManager.referencedPRs` lists everything under `refs/prpatrol` by PR number, and `WorktreeManager.numbers` unions it with checked-out worktrees. A new `refs/prpatrol/reviewed/<n>` namespace must be checked against that parsing (Phase 5).

## 3. Decisions to confirm

Recommendations are mine; each is easy to reverse. **All decisions D1–D8 are confirmed (2026-12-06); D2 as recommended (`yourMove` default).** D7 is answered by Phase 1's reading, so it can wait.

**D1. What "Reviewed" means (§4.1a).** *Recommend:* the PR counts as reviewed when findings were posted, a pending review was created, or the run was closed with "Nothing to Post". Until then it reads "Findings ready", whatever a later run did. A run that ends with a valid `findings.json` holding no findings and no resolutions counts as reviewed without a click, **when the run ends** (headless: on conclude; interactive: when the session ends). It does not count the moment an interactive file appears, because the agent may rewrite it while I'm steering. The row then reads "Reviewed — no findings" so the automatic step is visible (principle 4).

**D2. Dock badge.** *Recommend:* count "Your move" PRs, excluding snoozed and muted ones, behind a new optional key `notifications.dockBadgeCounts: yourMove | unseen`, default `yourMove`. Reason: unseen clears when I glance at a PR, which is the problem this round fixes. Setting `unseen` restores SPEC §10 behaviour exactly. This lands in Phase 4 and changes a default, so say if you'd rather default to `unseen`.

**D3. Does "Nothing to Post" dismiss the findings (§4.5)?** *Recommend:* it only closes the run. The confirmation has a checkbox "Don't raise these again on this PR", off by default, which writes dismissals. Closing a run I haven't read shouldn't silently suppress it forever; dismissals lapse when the quote changes anyway, so opting in is cheap.

**D4. "Open in Editor".** *Recommend:* system default for the file (`NSWorkspace`), plus an optional key `review.editorApp` holding an absolute `.app` path. No shell, no line-number argument (neither route can carry one safely). "Open on GitHub" carries the line.

**D5. "Review requested from me" badge.** *Recommend:* out. Team review requests can't be matched to me without extra queries, so the badge would be right for direct requests and silently wrong for team ones. Revisit if you want direct-only.

**D6. Where "Your move" sits.** *Recommend:* beside Needs Attention, not replacing it. Order: Your move, Waiting on others, Done, then the existing entries unchanged. Needs Attention (unseen) stays so a wrong rule can't hide anything; All Eligible is unchanged regardless.

**D7. Anything Phase 1's reading changes.** Answered at the end of Phase 1. Candidates already visible: Cursor's CLI change (note 5 above); `.grok/` and the four other open sanitizer paths; any agent that reads a file the sanitizer doesn't know.

**D8 (new). Where the living spec lives. Decided:** `SPEC.md` at the repository root, moved out of the archive (the archive no longer holds a copy). **It stays focused on functional outcomes** and must not become a catalogue: see the spec-writing rule in §1.

**Assumptions I'll proceed on unless told otherwise**
- A1. J/K selection marks seen after a short rest (about 1 s, cancelled by the next move). Clicking a row marks seen immediately, as now, because a click is deliberate.
- A2. "Eligible for how long" (§4.3) is measured from when PR Patrol first saw the PR eligible, stored as `eligibleSince`. GitHub's label timeline would need another query. On a repo's first sync that means "since first sync"; the row says "seen N days ago", not "waiting N days".
- A3. Snooze "until tomorrow" means the next local midnight plus 8 hours (08:00); "until the next push" means until `headSha` differs from the one at snooze time.
- A4. Confidence badge thresholds: high ≥ 0.8, medium ≥ 0.5, else low. Labelled with the number on hover.
- A5. Batch runs are always headless, post mode defaults to `triage` for the batch, and a batch of N never starts more headless runs than `maxConcurrent` at once (the rest show `queued`).

## 4. Cross-cutting design choices

- **One source of truth for what the agent inherits.** `AgentConfigSanitizer` gets a pure `plan(head:base:excluded:)` returning a `SanitizerReport` (kept, removed, skipped-and-why, altered). `apply` runs `plan` and then executes it. The briefing (Phase 2) calls `plan` too, so what the briefing shows is what `apply` does, by construction.
- **Per-agent instruction table in Core** (`AgentInstructionFiles`, Phase 1) maps each agent to the files it reads, the import syntax and which load on demand. The sanitizer keeps the union. A test asserts every path in any agent's table classifies as `.instructions` or `.other`, never nil, so the table and sanitizer can't drift apart.
- **Reviewed state moves off the session.** Phase 1 adds `v5` columns on `runs` (the run's `fingerprint`, and a `closedAs` disposition) so posting or closing a run can set `lastReviewedSha`/`lastReviewedFingerprint` from the run's own values, whichever process wrote it.
- **PR-level derived state lives in `PROverview`.** It gains `pendingRun` (latest run with unposted findings that no later run closed), and later `attention` inputs. Views read these; they don't recompute.
- **Diff summary as JSON on the PR row.** One optional `diffSummary` JSON column (`v6`, Phase 2) holds `configTouched: [String]` first, and file/line counts later (Phase 4) as optional fields, so Phase 4 needs no new migration for it.
- **Persisted per-PR preferences** (pin, mute, snooze) get their own small table in Phase 4.

## 5. Phases

Each phase ends with: build, full test run (count recorded), commit, report (§8). Sizes are relative: S, M, L.

### Phase 1 — Gaps and groundwork (M)

**Scope:** all of §4.1; "Nothing to Post" from §4.8; the digest notification [1]. Before code, decide D1 and D8.

**0. Branch and spec.** Create `improvements` from `build`. Commit this plan. `SPEC.md` is already moved back (staged); it goes in the same commit.

**1. §4.1d research first** (it feeds D7 and Phase 2, so it goes before the code that depends on it).
- For Claude Code, Cursor CLI and Copilot CLI, find and record in `docs/agent-cli-notes.md` (source and date for every line): which repository files it reads (nested ones, load-at-start vs on demand); path-scoped rule files; the import syntax; which user-level files and parent-directory files it reads.
- Claude Code is installed: use `--help` and a scratch-folder session to confirm what can be confirmed, plus [docs.claude.com / code.claude.com](https://code.claude.com/docs/en/memory) for memory and imports. Cursor and Copilot come from official docs and are marked unverified.
- Settle the five open paths: root `lsp.json`, `.github/plugin/`, `.plugin/`, `.cursor-plugin/`, `.grok/`. If a supported CLI loads anything from one in a repository, add it to the sanitizer with tests. If the docs don't say, list it in the report and leave the sanitizer alone.
- Re-check the Cursor adapter against the docs (note 5 above). Report; do not rewrite without asking.
- Put the result in Core as `AgentInstructionFiles` (agent → files read, import syntax, user-level and parent-directory locations). Sanitizer keeps the union; **it must not narrow anything it removes today.**
- Tests: the table↔sanitizer invariant above; each newly removed path, with case-folded and nested variants.

**2. §4.1a "Reviewed" means dealt with.**
- Trace every reader/writer first: `PRChip.of`, `SyncEngine.swift:189` (updated-event baseline), `SyncEngine.swift:222` and `StateStore.commit` (carry-over), `RunCoordinator.markReviewed` (two callers), the README sentences about the chip and events.
- Migration `v5`: `runs.fingerprint` (text) and `runs.closedAs` (text, nil | `posted` | `nothingToPost` | `noFindings`).
- `markReviewed` moves out of `received`/`finish` and into three places: a successful post or pending-review creation (`PostingService`), "Nothing to Post", and the automatic no-findings case (D1). Each writes the run's own `headSha` and `fingerprint`. The `findingsReady` event and notification keep firing where they fire now: only the reviewed fields move.
- `PROverview.pendingRun`: the latest run with `findingsReady` status and no `closedAs`, not superseded by a later run that reached `posted`/closed. `PRChip.of` shows "Findings ready" from `pendingRun` before it looks at the latest run, so a cancelled later run can't mask it.
- **Known consequence to handle, not hide:** while findings are unposted, `lastReviewedFingerprint` is unset, so the `updated` event baseline falls back to `lastSeenFingerprint`, as for a never-reviewed PR. A push after findings were produced but before posting therefore raises `updated` against the last-seen state. I judge that right (the findings may be stale; the user should know) and will say so in the SPEC §5 text. Tests pin it.
- Tests: cancelled later run doesn't turn the chip to "Reviewed"; posted → reviewed at the run's head, not the PR's current head; post after a push records the run's fingerprint; clean rebase after posting stays quiet; no-findings headless run → reviewed, interactive empty file mid-session → not yet; Nothing to Post → reviewed; a poll finishing mid-post doesn't undo it.

**3. "Nothing to Post" (§4.8).** A button on the Findings banner and the run's row. Closes the run (`closedAs = nothingToPost`) and marks reviewed. A dialog, state-driven (no `runModal`), carries the D3 checkbox (the dismissal write itself lands in Phase 3; in Phase 1 the checkbox is absent and the button only closes). Test: closing is idempotent and only valid for a run with a valid findings document.

**4. §4.1b notification toggles.** `NotificationEvents` gains `reviewSubmitted: Bool?` and `newFeedback: Bool?`. `wants` uses the key if present, else `threadReply`. Settings gets two toggles that write a concrete value; absent keys stay absent when the file is rewritten. Tests: absent follows `threadReply` both ways; explicit `false` with `threadReply: true` is silent; existing configs load unchanged.

**5. §4.1c coalesced notifications.** `NotificationPlan.prKeys: [String]` (first key stays for the single case). `userInfo` carries all keys. A click opens a transient sidebar item "From notification (N)" listing exactly those PRs, **without** calling `markSeen`; selecting one marks it. Pure helper tested for planner output and for the click-resolution (keys → overview list, skipping PRs that have since closed).

**6. Digest on unlock [1].** A poll that follows an unlock/wake (the catch-up poll) that would produce more than one repository notification produces one digest ("5 PRs across 3 repositories") whose click uses the same transient list as step 5. Pure `NotificationPlanner.digest`; the app decides "after unlock" and passes a flag. Test: digest only when >1 repo; single-repo unlock polls keep their normal notification; first-sync suppression unaffected.

**Files likely touched:** `Agents/` (new table), `Git/AgentConfigSanitizer.swift`, `Runs/RunCoordinator.swift`, `Posting/PostingService.swift`, `State/{Records,StateStore}.swift`, `Sync/{PRPresentation,NotificationPlanner}.swift`, `Config/Config.swift` (+ template, validator), app `Notifications.swift`, `MainView.swift`, `ReviewControls.swift`, `SettingsView.swift`.

**Done when:** all of §4.1 behaves as above; docs updated (SPEC §4, §5, §10, §11; README; agent-cli-notes); D7 answered in the report.

### Phase 2 — Briefing, read-only (L)

**Scope:** §4.2 stages 1 and 2, the run inspector, and the two [2] items.

**Core (`PRPatrolCore/Briefing/`)**
- `ReviewBriefing.make(pr:settings:harness:…)`:
  - **Prompt:** `PromptRenderer.render` with real parameters (worktree path is deterministic, SHAs from the PR record, merge base from one `git merge-base` in the mirror through `mirrors.exclusively` + `restoreConfiguration`).
  - **Launch line:** the adapter's `arguments(_:)` for the resolved settings, plus denied commands and `extraArgs`. A placeholder stands in for the not-yet-assigned session id.
  - **Inherited files:** `AgentConfigSanitizer.plan` over the base tree: path, blob id, size, which agents read it (`AgentInstructionFiles`), and whether it will be skipped as too large or as an escaping symlink.
  - **User-level and parent-directory files** from the table: paths and sha256 only, size-checked, never contents; always labelled "expected" and "PR Patrol does not control these". Never "loaded".
- Before a run the briefing is labelled "as of last poll @sha", because preparing the worktree fetches again. No new network calls.
- `AgentConfigSanitizer.apply` returns its `SanitizerReport`. At the existing before-launch capture, `RunArtifacts` writes `instructions.json` and `launch.json` into the run folder, through `Redactor`. `launch.json` holds arguments, `extraArgs` and denied commands; **no environment values, no tokens.** Old runs have neither file; the inspector says so plainly.
- **Stage 2.** Classify the head tree too, and compute against the **merge base** (not the base tip) what the PR adds, changes or deletes:
  - instruction files: "base version used; the PR's change is only in the diff";
  - other agent configuration (hooks, settings, MCP/language servers, skills, commands, subagents): "removed from the worktree".
  - Scan each kept instruction file's base blob (size-checked) for import lines using the §4.1d syntax. Resolve each target by string logic on tree paths only (no filesystem access, nothing built from a PR string): another kept instruction file, an ordinary repository file, or a path outside the repository. For an ordinary file the PR changes, show a prominent flag (this is the hole the README admits to, now visible per PR). **Do not pin imports to base** (the agent would review stale content).
  - `diffSummary.configTouched` (migration `v6`), computed in the existing fingerprint step from the `--raw` diff already run, so it costs no extra git call. A badge on the PR row when it touches agent configuration or CI files (`.github/workflows/**` and similar, named in one list in Core).

**App**
- Run Options sheet: collapsed "Prompt and instructions" section, one-line summary always visible (e.g. "deep-review + contract v1 · 4 inherited files (2 read by claude)"). Expanded: files with size and a View button (plain text), and "View prompt" reusing `PromptPreview` (lifted out of `HarnessSettingsView.swift`'s private scope) with real parameters.
- Overview tab: same summary line under the Review button. ⌘↩ is unchanged: no extra click, nothing waits for the briefing to load.
- **Run inspector** (a sheet/inspector, not a sixth tab) opened from a Runs row and the Terminal toolbar: Prompt, Instructions, Launch, Files panes read from the run's folder. Plain text for anything PR-derived.
- [2] Resolved defaults (agent, mode, harness, post mode) shown under the Review button.
- [2] "Harness edited since this run": compare the run's stored `harnessSha` with the harness file's current hash; show in the inspector and Runs row.

**Tests:** the briefing's file list equals what `apply` writes for the same trees; an oversized file and an escaping symlink appear as skipped, with reasons; PR-added/changed/deleted instruction files are reported from the merge base; import scanning classifies kept/ordinary/outside and flags a PR-changed ordinary target; `launch.json` contains no environment and no token even when `extraArgs` holds one (redaction); sanitizer behaviour is unchanged for every existing test; the user-level listing never reads contents.

**Verification limits:** the app target has no tests; I'll run `make run` and exercise the sheet, Overview line and inspector against a scratch home, and say what I only compiled.

**Done when (from the brief):** ⌘↩ behaves exactly as before; for any finished run made after this change the inspector shows the prompt, launch line and instruction files that run used.

### Phase 3 — Findings I can check, and dismissal memory (L)

**Scope:** §4.4 and §4.5.

**§4.4 Findings I can check in place**
- Under each finding: the diff hunk it is anchored to from the run's saved `context/diff.patch` (reusing `UnifiedDiff`), the quoted lines highlighted, and the suggestion as a small diff. Plain monospaced text; the hunk is PR content.
- Confidence badge and sort-by-confidence (A4).
- Include checkboxes and Edit in **every** post mode, before posting. (In headless `comment` mode the run posts on its own, so these only matter for held findings: I'll say so in the Findings tab rather than show dead checkboxes after a post.)
- "Open on GitHub" at the line (URL built from the PR URL and head SHA; path percent-encoded). "Open in Editor" (D4) only while the worktree exists; the path is PR-controlled, so it must resolve inside the worktree after symlink resolution, and goes to `NSWorkspace` as a URL, never a shell string.
- Keys: next/previous finding, include/exclude, edit.

**§4.5 Dismissal memory**
- Migration `v7`: `triage` (runId, findingId, excluded, edit JSON) and `dismissals` (prKey, fingerprint, path, quote, findingText, reason, runId, createdAt, undoneAt). Triage choices and edits are saved as made, so quitting loses nothing; `AppModel.posts` becomes a cache over this.
- `PostingPlanner` gains a `dismissals` input and a skip reason shown as "skipped: you dismissed this", with Undo. Nothing about a dismissal goes to GitHub.
- A dismissal lapses when the quoted code changes, using the same rule as the planner's existing changed-quote handling. I'll read `PostingService.swift:270-295` first to reuse the probe rather than write a second one; the brief's "(unverified)" claim that this probe only runs for threads others resolved gets confirmed or corrected here.
- Tell the agent: write `context/dismissed.json` (fingerprint, path, one-line finding text, reason). **This changes the contract:** `PromptRenderer.contractVersion` 1 → 2, SPEC §7.2 updated, `RunMeta.contractVersion` records it. The findings schema is unchanged (`schemaVersion` stays 1). Existing harnesses keep working; the contract text is app-owned.
- Optional one-line reason when dismissing. Hook D3's checkbox for "Nothing to Post" to the same write.

**Tests:** hunk lookup incl. renames, deletions, multi-hunk and a quote outside the diff; confidence sort stability; triage survives a restart (new `StateStore` on the same file); planner skip for a dismissed fingerprint, lapse when quote changed, Undo restores; an edited finding keeps its fingerprint rules; "Open in Editor" refuses a path that escapes the worktree via `..` and via symlink; `dismissed.json` content and contract version in the rendered prompt.

### Phase 4 — Your move, and the [4] items (L)

**Scope:** §4.3 and the smaller items marked [4].

**Core**
- `Attention` beside `PRChip`: a pure function `(overview, viewer, now) → [AttentionReason]` with reasons: findings waiting (`pendingRun`); failed run; updated since my review; tracked unresolved thread whose last comment isn't mine (last-comment author comes from `PRRecord.detail`, compared with `RepoRecord.viewerLogin`); never reviewed, with how long it has been seen eligible (`eligibleSince`, A2; migration `v8`); and on my own PRs: changes requested, approved, new feedback (from `reviewDecision`, finally read, and unseen events).
- `AttentionGroup` from the reasons: **Your move / Waiting on others / Done.** Every open eligible PR is in exactly one. Snoozed PRs go to Waiting on others with the reason "snoozed until …", which keeps the invariant. A property-style test generates overviews across the state space and asserts the invariant and that reasons and group agree.
- `v8` also adds per-PR preferences: pinned, mutedUntil/muted, snoozeUntil, snoozeSha (A3). Repository mute is `repositories[].muted` (optional, default false) in config. Muted PRs stay listed; no badge, no notification.
- Dock badge per D2 and the key `notifications.dockBadgeCounts`.

**App**
- Sidebar entries (D6). The reason shows on the row in a few words; the unseen dot stays as a separate signal. All Eligible is unchanged.
- Snooze menu (until next push / until tomorrow), pin, mute PR, mute repository, "Mark as Unseen". J/K marks seen only after the selection rests (A1).
- **[4] items:** search field and sort options in the list; lines and files changed on each row (`MirrorManager.compute` already runs `--numstat` and discards the counts: return them into `diffSummary`, optional fields, no new migration); per-repository "Excluded" list showing `PRRecord.exclusion`; Activity entries that open the thread they're about (events carry a thread id); shortcuts ⌘1–5 for the tabs, open on GitHub, next unseen; menu bar item listing running sessions and runs with findings ready, not only unseen PRs.
- Not doing (D5): the "review requested" badge, so no `reviewRequests` in the list query.

**Tests:** invariant above; each reason in isolation and in combination; snooze lapse on push and on the clock (injected `now`); mute suppresses badge and notification but not listing; `numstat` counts parsed for binary, rename and no-newline cases; `eligibleSince` set once and never reset by later polls.

**Config/doc updates:** SPEC §4 (`dockBadgeCounts`, `repositories[].muted`), §10, §11, §12; README config table and shortcuts.

### Phase 5 — After a push (M)

**Scope:** §4.6 and the quick reply and resolve controls [5].

- For a PR updated since my review: files changed between the reviewed head and the current head (`git diff --name-status` in the mirror, through `mirrors.exclusively`), and a compare link to GitHub (host-aware, so GHES works).
- For each open PR Patrol thread: "quoted code changed" or "untouched", reusing `AnchorCorrector.locate` and the file-size guard.
- **Pin the reviewed commit:** `refs/prpatrol/reviewed/<n>` set when a PR becomes reviewed (Phase 1's three triggers), so a force-push can't make it unreachable. Deleted in `deleteRefs`. Before shipping it I'll check `referencedPRs` parsing (note 7) so the janitor treats the ref as belonging to an **open** PR while it's open and as stale only after close. Test with a mirror that has all three ref kinds.
- A third shipped harness, **"Re-check earlier findings"**, in `HarnessTemplate`: it only confirms or rejects fixes to earlier findings and reports `resolutions`, with `findings: []`. Offered from the "updated since review" chip and from the "updated" notification action. It goes through the normal run path, so ⌘↩ and the posting rules (replies and resolves follow `postMode`) are unchanged.
- [5] Quick reply box and Resolve on tracked threads: `GitHubClient.reply(toComment:)` exists; Resolve uses the existing resolve mutation. Each needs an explicit click, shows the exact text first, never auto-sends, and plain-text-renders the thread it replies to.

**Tests:** changed-files list after a force-push (using the pinned ref); janitor keeps the ref for an open PR and deletes it for a closed one; thread probe labels; the re-check harness renders and validates against the contract; reply/resolve go through the mock and are never called without the click path (the model API requires an explicit action argument).

**Live check:** reply/resolve against the sandbox only, after asking.

### Phase 6 — Recovery and batches (L)

**Scope:** the rest of §4.8, then §4.7.

**Recovery**
- Inspector (Phase 2) gains the end of `stderr.log` and the transcript, both through the redactor, size-capped, plain text.
- "Retry with…": opens Run Options filled in from the failed run (`RunRequest(repeating:)` provides the values).
- "Ask the Agent to Fix It" on the invalid-findings banner (`ReviewControls.swift`). It shows exactly what it will send, and sends the validation problems to the live session only on click. For a finished run it offers Continue in Terminal first. **PR Patrol never types into a session without a click.**
- A warning when a run starts and I already have a pending review on the PR: checked asynchronously after the start, shown as a banner on Overview. It never delays or blocks ⌘↩ (principle 1). The posting-time check in `PostingService` stays.
- A banner on the Terminal tab when the PR's head moves during a session: pure `HeadDrift.of(run, pr)` in Core.

**Batches**
- Multi-select in the list and "Review N Selected". A confirmation shows the count, harness, agent and post mode. Batch runs are headless and post mode defaults to `triage` (A5), so a batch never posts unattended unless I change it in that dialog.
- Queue view under Sessions: each run's position and a cancel button. This needs `RunCoordinator` to expose the waiting order of `acquireSlot` and to cancel a `queued` run cleanly (re-reading state after each `await`, per the re-entrancy rule).

**Tests:** batch requests are headless + `triage` by default and the posting service holds them; the coordinator queues beyond `maxConcurrent`, reports positions, and cancelling a queued run frees its place without starting it; head-drift detection; "Fix It" text is built from the validation errors and sending requires the explicit action; pending-review warning is non-blocking (start succeeds while the check is in flight or fails).

### Phase 7 — Instruction switches (M)

**Scope:** §4.2 stage 3.

- A checkbox per inherited file in the expanded list, on by default. Off leaves that file out of the worktree for this run. `AgentConfigSanitizer.apply` takes the excluded set and skips them when writing base copies back. The head copy is already removed, so an excluded file is simply absent and doesn't show as a change.
- Persist the set on the run record (migration `v9`, JSON column) and in `instructions.json`, so **Retry** (`RunRequest(repeating:)`) and **Continue in Terminal** (both prepare the worktree again) keep the exclusion instead of silently restoring files.
- Optional `repositories[].instructionExcludes` (globs via `PathGlob`), shown in the sheet as "off by repository setting". Sheet choices are not remembered for the next run.
- **Subtract-only.** A switch can leave out a base-branch file; it can never select the PR's version or add a file. The excluded set is compared against base-tree paths only and is never used to build a filesystem path.
- When anything is switched off, show a neutral note: repository instructions can include guardrails (for example "never run migrations") and the agent has full shell access.

**Tests (from the brief):** an excluded file is absent and isn't shown as a change; Retry and Continue in Terminal keep the exclusion; an excluded path that isn't in the base tree has no effect; the PR's version of an instruction file never reaches the worktree, with or without exclusions. Plus: glob excludes match case-folded and nested paths the way `classify` does; ⌘↩ with no exclusions behaves as before.

### Phase 8 — Documents (S)

Bring `SPEC.md` (per D8, as outcomes, not detail) and `README.md` up to date with everything above, check `docs/agent-cli-notes.md` has source and date on every new claim, and list what is still open (the unverified Cursor/Copilot items, any sanitizer paths left alone, D5 if still out). The per-phase doc updates are the main work; this phase is the read-through that catches drift.

## 6. At a glance

**Migrations** (numbers assigned in the order written):

| # | Phase | Change |
|---|---|---|
| v5 | 1 | `runs.fingerprint`, `runs.closedAs` |
| v6 | 2 | `prs.diffSummary` (JSON) |
| v7 | 3 | `triage`, `dismissals` tables |
| v8 | 4 | `prs.eligibleSince`; `prPreferences` table |
| v9 | 7 | `runs.excludedInstructions` (JSON) |

**Config keys (all optional):** `notifications.events.reviewSubmitted`, `notifications.events.newFeedback` (P1, absent → `threadReply`); `review.editorApp` (P3); `notifications.dockBadgeCounts` (P4); `repositories[].muted` (P4); `repositories[].instructionExcludes` (P7). Each gets a spec §4 line, a README row, and a Settings control.

**Contract:** version 1 → 2 in Phase 3 (`context/dismissed.json`). `findings.json` schema unchanged.

**New run-folder files:** `instructions.json`, `launch.json` (Phase 2), both redacted.

**New mirror ref:** `refs/prpatrol/reviewed/<n>` (Phase 5).

## 7. Risks

| Risk | Mitigation |
|---|---|
| Moving `markReviewed` changes when `updated` fires | Traced in Phase 1 before editing; behaviour documented; tests pin both orders |
| Briefing drifts from what the sanitizer does | Both call one `plan` function |
| Import scanning reads PR-influenced content | Scans base blobs only, size-checked; targets resolved as strings; display is plain text |
| Sanitizer change opens a hole | Union never narrows; table↔sanitizer invariant test; case-fold and nested tests on every change |
| Cursor/Copilot facts wrong (unverifiable here) | Marked unverified; adapters not rewritten without asking; work-machine check listed in Phase 8 |
| UI untested by the harness | Logic in Core; each report separates "ran with `make run`" from "only compiled" |
| "Your move" rules hide or mislead | All Eligible and Needs Attention unchanged; the group invariant is tested; reasons are shown on the row |
| Default change in D2 surprises | One key restores old behaviour; called out in the Phase 4 report |
| Live GitHub writes | Mocks first; sandbox only, and only after asking |

## 8. Phase report template

Plain language, each phase:
- what now works, and how I checked it;
- what I ran in the app with `make run`, and what I only compiled;
- what is stubbed or left out, and why;
- what I verified against docs or `--help` (source, date) and what I assumed;
- test count before and after;
- anything that needs a decision from you.

## 9. Phase reports (written as each phase finishes)

### Phase 2 and work item C (2026-12-06)
- **Works, checked by tests:** the briefing (prompt, launch line, inherited files with who reads them, what the PR changes in agent files from the merge base, imports the PR can influence, user-level files as paths and hashes only); `launch.json` and `instructions.json` saved per run through the redactor; the briefing's file list equals what the worktree got; Cursor now drives Grok Build or legacy `cursor-agent`, chosen by reported version.
- **Compiled only, not run with `make run`:** the Run Options section, Overview lines, the `config` badge, the Runs-tab "Show Setup" and the "harness edited" tag. The launch smoke test was refused by the auto-mode check and I did not work around it.
- **Left out / changed:** the inspector is a "Show Setup" disclosure on the Runs row rather than a sheet; the prompt and per-file "View" buttons are not separate (the prompt is in the briefing, files are listed by path and size).
- **Docs:** `docs/agent-cli-notes.md` has the Grok Build section (sources, inferred points, trust behaviour).
- **Needs you:** see the final report (Grok folder trust in headless mode; `--sandbox`/`--no-memory` not applied).

### Phase 3 (2026-12-06)
- **Works, checked by tests:** diff excerpts with quoted lines for single, multi-line, renamed, deleted, left-side and long hunks; suggestion rows; confidence steps; GitHub permalink and worktree-file containment (`..`, symlinks, absolute and `~` refused); triage saved per run and read back by a new store on the same file; dismissals per PR (idempotent, undoable, lapse when the quote changes, ignore rewording); `dismissed.json` always written; contract version 2.
- **Changed from the plan:** triage is one JSON document per run (`triage` table) rather than a row per finding, since `Triage` already holds its own consistency rules. A dismissal's "lapse" is the fingerprint itself (path, category, quote), so no second probe was needed; the existing thread probe is untouched.
- **Compiled only:** the Findings tab (excerpts, confidence sort, checkboxes in every held run, Dismiss sheet, Undo, key shortcuts j/k/x/e/d, Open on GitHub / in Editor) and the two-button Nothing to Post dialog.
- **Not done:** Open on GitHub is offered for right-side findings only (a left-side line number belongs to the merge base, not a commit I could name safely).

### Phase 4 (2026-12-06)
- **Works, checked by tests:** every reason on its own and combined; the group invariant over 2,304 generated states (each open eligible PR in exactly one group, reasons and group agree); snooze lapsing on a push and on the clock; "until tomorrow" as the next local 08:00; `eligibleSince` set once and never moved by later polls; preferences surviving polls; mute keeping a PR out of the badge and notifications; dock badge modes; search and sort (pinned first, stable); mark-latest-unseen.
- **Compiled only:** the new sidebar entries, row reason/size/seen-ago lines, row menu (snooze, pin, mute, unseen), search field and sort picker, ⌘1–5 / ⌘O / ⌘J, J/K rest delay, Activity-to-thread jump, the repository "Left out right now" list and Muted toggle, the badge-mode setting, the menu bar's running/findings-ready sections.
- **Changed from the plan:** line and file counts were already in `diffSummary` from Phase 2, so there was nothing to add to `MirrorManager` for them. Preferences are their own table rather than columns on `prs`, so a poll can never overwrite them. "Mark as Unseen" re-opens the latest event rather than inventing one. The default sidebar stays Needs Attention (D6 said "beside").
- **Not done:** thread jump scrolls to and highlights the thread; it does not open it in an expanded form (the Threads tab has none).

### Phase 5 (2026-12-06)
- **Works, checked by tests:** changed files since the reviewed head (added, modified, deleted, renamed, capped at 200) including after a force-push, because the reviewed commit is pinned at `refs/prpatrol/reviewed/<n>`; a test that prunes the mirror shows an unpinned head is lost and a pinned one survives; the ref is removed with the PR and the sweep keeps it for open PRs; thread labels (quoted code changed, untouched, file removed); compare link built from the PR's own address (any host), commit ids validated; the re-check harness validates and renders with the contract, is seeded once into older homes and stays deleted if deleted; reply preview/send and resolve (secrets removed, empty/unknown refused, nothing sent for a closed PR).
- **Live, against `NeverOddOrEven/pr-patrol-sandbox` only** (confirmed private, "Throwaway test repository for PR Patrol", owner is me): `LiveSandboxWriteTests` (skipped unless `PRPATROL_LIVE_SANDBOX_REPO` ends in `-sandbox`) posted one comment on PR #2, replied, resolved it, and read back both. It left one resolved thread on that PR.
- **Compiled only:** the "Since your review" Overview section, Reply…/Resolve… on the Threads tab with the preview sheet and confirmation, the "Re-check earlier findings" notification action.
- **Changed from the plan:** the pin is set at the three "reviewed" triggers, but failing to pin never fails the post. The re-check harness is offered from the Overview section and the notification, not from the list chip. The notification action shows only when a push is all that happened.
- **Not done:** reply/resolve are offered only when the thread has a first comment with a database id and the PR is open.

### Phase 6 (2026-12-06)
- **Works, checked by tests:** head-drift detection (only for an active run on an open PR whose head differs); the fix-it message is one plain line, control characters removed, length-capped; log tails are the last bytes, redacted, without control characters and with the cut first line dropped; batch requests are headless and `triage` by default, deduplicated, and a batch run's findings are held by the posting service; queue positions in order, cancelling a middle run renumbers the rest and it never starts; pending-review check is quiet on failure or for an unknown PR.
- **Compiled only:** the inspector's log excerpts, Retry with… (Run Options seeded from the run, button reads "Retry"), the Ask the Agent to Fix It banner button and its sheet, typing into the live session (a line, then Return 200 ms later), the head-drift banner on Terminal, the pending-review banner on Overview, multi-select in the list with Review N Selected, the batch sheet, the queue panel under Sessions.
- **Changed from the plan:** the queue is a view over the coordinator's existing waiting list (it now announces changes), and cancelling a queued run already worked, so only tests were added for it. A batch skips a pull request that already has a session and says how many.
- **Open:** Return after the typed line is sent as a separate keystroke because a TUI may treat text and newline arriving together as a paste; not verified against any real agent.

### Phase 7 (2026-12-06)
- **Works, checked by tests:** a switched-off base file is absent from the worktree and `git status` stays clean even when the PR changed it; the PR's version of an instruction file never reaches the worktree with or without switches; a path that isn't in the base tree (new, `..`, absolute, `~`, empty, an ordinary source file) changes nothing, and the resulting report equals the plain one; repository globs match case-folded, at any depth when they have no `/`; an import of a switched-off file reads as "not in the worktree"; the briefing counts only what the agent gets and says how many are off; the choice is kept on the run, in `instructions.json`, through Continue in Terminal and `RunRequest(repeating:)`; a repository pattern applies to every run but isn't recorded as a choice; old `instructions.json` and config files still decode.
- **Compiled only:** the per-file switches in Run Options, the guardrails note, "off by repository setting" rows, seeding the switches from a retried run.
- **Changed from the plan:** exclusion is decided inside the sanitizer's plan (before links are followed or prefixes marked altered) rather than as a filter on writes, so an excluded file can't cause an unrelated PR file to be treated as replaced. The excluded set is never used to build a path: only paths read from the base tree are written. Migration `v9` is `runs.excludedInstructions`.

### Phase 8 (2026-12-06)
- **Done:** read `SPEC.md` and `README.md` against everything above. Added what had drifted: the per-run record files in the layout, the re-check harness, instruction switches and `instructionExcludes`, batches and the queue, recovery tools, and a Status row saying which screens have not been driven by hand. `docs/agent-cli-notes.md` needed nothing new: no phase after the Grok section made a claim about a CLI, and every claim there carries its source and date. `SPEC.md` is now 514 lines (it was 502 when moved to the root).
- **Open, needs your decision:**
  1. **Grok Build and folder trust in headless mode.** The docs describe a trust gate; I deliberately don't pass `--trust`, so a headless Grok review may ignore the base branch's `AGENTS.md`. Either accept that, or say you want `--trust` (it would also trust the worktree's other files).
  2. **Grok `--sandbox strict`, `--no-memory`, and denying reads of its `auth.json`** are not applied: nothing was runnable here to check their effect.
  3. **Whether to condense `SPEC.md`.** It is still more detailed than the rule I set in D8 in places (§4 and §7 predate it).
  4. **"Review requested from me" badge (D5)** is still out.
- **Open, will be settled by use:** every Cursor and Copilot flag is documentation-only; "Ask the Agent to Fix It" types a line and then Return 200 ms later, unproven against a real TUI; Open on GitHub is offered for right-side findings only; a thread jump scrolls to the thread but doesn't expand it; the default sidebar entry is still Needs Attention.
- **Not run by hand:** the whole of the new UI (compiled and driven through its Core logic only). The launch smoke test was refused by the auto-mode check in Phase 2 and I did not work around it, so `make run` has not been done for any phase.
- **Live:** one write to `NeverOddOrEven/pr-patrol-sandbox` PR #2 (a comment thread, replied to and resolved). Nothing else was written outside this repository.
- **Next:** you weigh in on the open items; I finish what remains; you trigger the Fable 5.2 review. I have not started it.

### Weigh-in (2026-12-07)
Owner decisions on the Phase 8 open items, and what was done:
- **Grok trust:** per-repository opt-in, default off: `repositories[].grok.trust`.
- **Grok hardening:** per-repository opt-in, default off: `grok.hardened` (`--no-memory` and `--deny 'Read(**/.grok/auth.json)'`) and `grok.sandbox` (`workspace`, `read-only` or `strict`, validated). Flags and cautions are sourced and dated in `docs/agent-cli-notes.md`. Not run against a real Grok review. `strict` reads only the working directory, so it probably stops git reaching the mirror; `read-only` blocks writes to the working directory. Try on the sandbox repo first.
- **SPEC.md:** condensed as a whole to outcomes (516 → 203 lines), with the new decisions in §4, §7.4 and §14. Section numbers 3–11 are unchanged, so code comments citing them still hold; the old §12 (state schema), §14 (phases) and §16 (stretch list) are gone or reduced to "Not built". The earlier text of this plan that cites those sections is historical.
- **D5 badge:** stays out. **Open on GitHub** stays right-side only. **Thread jump** stays scroll-only. **Default sidebar** stays Needs Attention.
- **`make run`:** retried as asked and it was allowed this time. The app launched on a fresh home: it created `~/PRPatrol`, applied all nine migrations (v1–v9), seeded the two shipped harnesses (`deep-review` and `recheck`), logged "config.yaml loaded with 0 repositories", and stayed up until I stopped it. **No UI was driven:** a window screenshot was refused by the system (no screen-recording permission) and I did not work around it. So the new screens are still unseen in a running app.
- **Tests:** 335 in 68 suites pass (three added: Grok opt-ins applied only when asked, other agents ignoring them, config decode and validation).

## Superseded or left out by decision

What the phase reports above record as built another way or left out, each confirmed by the owner at the weigh-in or not asked for again:

- **Phase 2's run inspector** as a sheet with Prompt, Instructions, Launch and Files panes, and the prompt and per-file "View" buttons: built as a "Show Setup" disclosure on the Runs row (launch line, inherited files, log tails). The prompt is shown in the briefing before a run and is in the run's folder after it.
- **Phase 3's `triage` table** as a row per finding: one JSON document per run instead. A dismissal's lapse is the fingerprint itself, so no second probe was written. "Open on GitHub" is offered for right-side findings only.
- **Phase 4's "Review requested from me" badge (D5)**: left out. An Activity entry scrolls to and highlights its thread rather than opening it expanded. The default sidebar entry stays Needs Attention.
- **SPEC.md** was condensed as a whole to outcomes at the weigh-in, so the per-phase SPEC edits above survive only as outcomes.
