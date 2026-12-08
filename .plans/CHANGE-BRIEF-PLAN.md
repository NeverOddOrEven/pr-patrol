# PR Patrol — Change Brief

Status: **Built 2026-12-08: Phases 1–8 (spec, numbers, GitHub writes verified on the sandbox, baseline; the brief file,
contract v6, the Brief in Overview; the Ready to Post foundation and posting the brief; split proposals; the Split into
Stack session and its checks; Create Stack; README, spec check and a run of the app on the sandbox).**
Proposal 2 of `.plans/PRODUCT-PROPOSALS.md`, settled by interview. Written against `8e6d639` on `main`, on branch
`change-brief-plan`; rebased onto `941f2ff` for the build. Queue Autopilot (proposal 1) had landed only its Phase 1 by
then (`deb5785`, `941f2ff`: SPEC, baseline and verified agent flags, no code), so its contract v5, migration v13,
`heldPosts`, Ready to Post, gate, safeguards and `RunRecord.trigger` aren't on `main` (see "Phase 1 results").

## How to start the build

- This plan lives on its own branch, `change-brief-plan`, and stays there. It is never merged as a plan and never put
  on `main` by itself.
- To build it: in a worktree of your own (never the main checkout, where other sessions work), check out
  `change-brief-plan`, rebase it onto `main` as it is then, and build on that branch. Re-read this plan after the
  rebase and adjust it to whatever has landed on `main` since `8e6d639`, especially Queue Autopilot.
- At the end, fast-forward `main` to the branch locally. Don't push. The owner reviews first.
- **Numbers to confirm before Phase 2** (the build order isn't fixed, and other plans claim numbers too):
  - review contract (`PromptRenderer.contractVersion`): **v6**. `main` is at 4 and Queue Autopilot claims 5.
  - branch-session contract (`BranchSessionPrompt.contractVersion`): **v5**. `main` is at 4, and no plan claimed it when
    this was written.
  - state migration: **v14**. `main` is at v12 and Queue Autopilot claims v13.
  - Ready to Post kind: **`splitProposal`**. Queue Autopilot has `review`; proposal 4 plans `reply` and `resolution`.
  
  Run `git branch --list '*-plan'` and read each plan there and on `main`. Take the next free numbers if any of these
  are taken by then, and change them here and in SPEC.
- **Depends on Queue Autopilot** for the `heldPosts` table, the held-post kinds protocol, Ready to Post, the gate and
  `RunRecord.trigger`. If the agreed order builds this plan first, build those as `QUEUE-AUTOPILOT-PLAN.md` ("Posting and the
  gate") specifies them, with only this plan's kind in them. Queue Autopilot's build then adds its `review` kind and the gate.

## The ask

"Understand a big AI diff in minutes." AI-written pull requests are big, and the people who review them are
rubber-stamping them. A few have descriptions that claim changes the code doesn't make. The owner should be able to read
what a pull request really does, check it against what it says, see where their judgement is needed, and ask for a split
when it is too big to review well.

Owner's decisions (2026-12-08, by interview):
- **Own file, written first.** The agent writes `.prpatrol/brief.json` after reading the context and before reviewing.
  Overview shows the brief while the review is still running. A bad brief never blocks posting findings. A headless
  run that can't write the file can end with a `prpatrol-brief` tagged block.
- **Every full review produces one.** The brief is on by default for every harness. A front-matter flag turns it off,
  and the shipped Re-check harness ships with it off. Manual, batch, sweep and autopilot runs all produce one.
- **Mismatches and questions go to GitHub, nothing else.** On someone else's pull request, claims found **not found** or
  **partial**, and the questions for the author, go in the review body under their own headings. They follow the post
  mode and the autopilot gate. The change map, the unclaimed changes and "verify yourself" stay in the app.
- **Body-only review.** A review with no new findings but new mismatches or questions still posts, as a comment review
  with just those sections. A later review doesn't repeat a mismatch or question already posted on the pull request.
- **Own pull requests: kept in the app.** Mismatches and questions are never posted on the user's own pull requests,
  since the user is the author. The Brief shows them so the description can be fixed.
- **Hunk links open in the app.** A change-map group or a "verify yourself" item expands its hunks in place, as the
  Findings tab's diff excerpt does, with Open on GitHub and Open in Editor beside it.
- **"Verify yourself": opening counts, and Approve only says so.** Opening an item's excerpt marks it seen, for that
  brief, and this survives a restart. Approve's tooltip lists the items not yet seen. Approve stays one click with no
  confirmation.
- **List signal.** A row says "2 claims not found" or "split proposed" when the brief of its current content says so. Neither moves the
  pull request between sections or changes the Risk sort.
- **Split proposals on others' pull requests are always held.** A new Ready to Post kind, `splitProposal`, holds a
  conversation comment. It always waits for a click, even with the gate off, because asking for a split is a judgement
  about the whole pull request. Its "For your agent" part is **short and to the point: a prompt with as little detail as
  an LLM needs to carry out the rest.**
- **When to propose a split: the agent's judgement.** No size threshold. The contract says what a split worth proposing
  looks like, and the agent decides.
- **Split into Stack on the user's own pull requests, in this plan, in its last phases**, so it can be cut without
  touching the rest.
  - **Starts from a proposal.** The Brief of the user's own pull request offers Split into Stack when the brief of its
    current content proposes a split (⌥-click for Run Options). The proposal is the starting plan. The agent confirms
    the split in a short grill, builds the branches, and pushes once the user agrees.
  - **The original stays at the bottom.** Pull request #N keeps its base. Its branch is rewritten to hold the first
    part only and pushed with a lease. The new pull requests stack above it. #N's threads on code that moved up go
    outdated.
  - **Agent pushes, PR Patrol creates.** The agent pushes every branch as a session on the branch does today. When the
    session ends, PR Patrol shows a sheet of the new pull requests. One click on **Create** opens them through the REST
    API and updates #N's title and description. That click is the opt-in, as Rebase's is, and there is no setting.
  - **New pull requests match #N.** Same draft state. Titles and descriptions are drafted by the agent and editable in
    the sheet. PR Patrol never adds labels, so the user adds any required ones.
  - **Refused when pull requests are stacked on #N.** Moving them would take a base change and a rebase, a second new
    kind of write. #N may itself be stacked on another pull request.

### Decided while planning (change any of these before Phase 2)
1. **Commit messages join the context.** The contract says `pr.json` holds "commit ids", but `PRContext` has none
   (`ReviewContext.swift:4`). Claims come from commits as well as the description, so the context gains
   `commits.json`: each commit's id, author name, date and full message. It is read from the mirror with `git log`
   from merge base to head, not from the REST endpoint, which stops at 250 commits. It is capped at 500 commits, with
   each message cut to 4 KB and a note when anything was cut. The contract's `pr.json` line is corrected.
2. **Locations, not hunk ids.** Every brief item points at code as a path and line range with a side, as a finding does. PR
   Patrol maps them onto the diff's hunks. A location outside the diff is kept and shown as "not in the diff". Hunk
   ids would change between rewrites of the file, so they aren't used.
3. **Hunks no group covers are shown.** PR Patrol works out which hunks no change-map group covers, and shows them as a last
   group, "Not in the agent's map", so an incomplete map can't hide code.
4. **Validation is per document, recovery as for findings.** A structurally bad `brief.json` is shown with the parser's
   reason. In a live session, "Ask the Agent to Fix It" is offered as for findings (SPEC §11, Recovery). Posting
   findings never waits on it.
5. **Which brief Overview shows.** The newest one from a run on this pull request. Once the pull request has changed since (by
   fingerprint, so a rebase doesn't count), the Brief says "Brief of `abc1234` · changed since" with the existing comparison
   link. Row signals and the Approve tooltip use only a brief of the current content. Re-checks never replace a brief.
6. **Run Options.** A "Change Brief" switch, from the harness by default, showing its source as the other options do. A
   retry keeps it.
7. **Triage.** In `triage` and `pending` post modes and before a manual post, the mismatches and questions that would be
   posted are listed in the Findings tab under "From the brief", each with an include switch. They can't be edited:
   they are the agent's reading of the description. Choices survive quitting, as findings' do.
8. **Repeats.** Each posted mismatch or question carries a hidden marker with a fingerprint of its normalised text (lower case,
   whitespace collapsed) and, for a claim, its source. Later reviews read markers from the user's own earlier review
   bodies, which is where findings' markers are trusted today, and skip a match.
9. **The split proposal's life.** It is made when a run on someone else's pull request ends with a brief that proposes a
   split. A later run's proposal supersedes it. A later brief with no split closes it. Posting settles it. A
   pull request whose last posted proposal has the same normalised prompt gets no new item.
10. **Split branch names are PR Patrol's.** The new branches are `<#N's branch>-part-2`, `-part-3` and so on, built
    from a name already checked to be safe in a command, plus digits. PR Patrol checks before the session starts that none exists on the remote.
11. **Nothing is lost in a split.** The top part's tree must equal #N's head when the session started. The agent is
    told to check this before pushing, and PR Patrol checks it again before the sheet offers Create. A difference is
    shown as a warning with the diff stat, and Create then needs a second click.
12. **Forks are refused.** Split into Stack needs #N's head branch in the repository itself, since stacks are worked
    out only there (SPEC §11, Stacks).

## Verified before planning (2026-12-08)

| Fact | Where |
|---|---|
| The prompt is header, body, footer, `---`, contract; contract v4 | `PromptRenderer.swift:4`, `render` |
| `pr.json` has no commits, though the contract says it has commit ids | `PRContext` (`ReviewContext.swift:4`), contract text in `PromptRenderer.contract` |
| `findings.json` is schema 1 and is validated whole; the headless fallback reads a tagged fenced block | `FindingsParser.parse`, `FindingsParser.fencedBlock` (`Findings.swift`) |
| A worktree's `findings.json` is watched and copied, redacted, to the run's folder | `RunArtifacts.swift:31,57`, the watcher at `RunArtifacts.swift:196` |
| A first review with nothing to report posts a summary-only review. A later one whose findings are all skipped posts nothing | `PostingPlanner.plan` (`PostingPlanner.swift:237-241`) |
| The review body is the summary, then sections under headings, with markers read back from it | `CommentRenderer.body`, `PostingPlanner.markingOmitted` |
| The app shows diff only as per-finding excerpts | `HunkExcerpt` (`FindingContext.swift:17`), Findings tab |
| Approve's tooltip already lists what is still open | `ApproveButton` (`ReviewControls.swift:118`), `Approval.reservations` |
| Branch sessions have their own contract, v4, and kinds `fix`, `fixStack`, `rebase`, `blank` | `BranchSessionPrompt.swift:7`, `SessionKind` (`RunTypes.swift:191`) |
| A push command is built only from checked names | `PushTarget` (`PushTarget.swift`) |
| The GitHub client has no way to create a pull request, edit one, or post a conversation comment | `GitHubClient` protocol (`GitHubClient.swift:36-62`) |
| Latest migration is v12 on `main` | `StateStore.swift` |

GitHub REST, read from docs.github.com on 2026-12-08 (the docs name API version `2026-03-10`; PR Patrol sends no version
header today and keeps it that way):

| Endpoint | Shape | Source |
|---|---|---|
| Create a pull request | `POST /repos/{owner}/{repo}/pulls`. `head` and `base` required, plus `title`, `body` and `draft`. `head_repo` only across repositories. 201, or 403, or 422 "Validation failed". The docs don't say which cases give 422 | [pulls#create-a-pull-request](https://docs.github.com/en/rest/pulls/pulls#create-a-pull-request) |
| Update a pull request | `PATCH /repos/{owner}/{repo}/pulls/{pull_number}`, optional `title`, `body`, `base`, `state`. 200, 403, 422 | [pulls#update-a-pull-request](https://docs.github.com/en/rest/pulls/pulls#update-a-pull-request) |
| Conversation comment | `POST /repos/{owner}/{repo}/issues/{issue_number}/comments`, `body` required. 201, 403, 404, 410, 422 | [issues/comments#create-an-issue-comment](https://docs.github.com/en/rest/issues/comments#create-an-issue-comment) |
| Commits of a pull request | At most 250. Not used: commits come from the mirror | [pulls#list-commits-on-a-pull-request](https://docs.github.com/en/rest/pulls/pulls#list-commits-on-a-pull-request) |

The endpoint pages list no token permissions. Phase 1 found them in GitHub's separate list of permissions for
fine-grained tokens and tried the writes on the sandbox repository (see "Phase 1 results").

git 2.54 (`git push --help`, `git log --help`):
- `--force-with-lease=<refname>:<expect>` with an empty `<expect>` means "the named ref must not already exist". New
  split branches are pushed with it. It is the only lease form git calls stable.
- `git log` placeholders `%H`, `%an`, `%aI`, `%B`, `%x00` and the `-z` option exist as used for `commits.json`.

## Design

### The brief file (`PRPatrolCore/Brief/BriefDocument.swift`)
`.prpatrol/brief.json`, schema 1, capped at 500 KB:
```json
{
  "schemaVersion": 1,
  "overview": "two or three sentences: what this pull request does",
  "claims": [
    { "id": "C1", "claim": "what the description or a commit says", "source": "description | commit <sha>",
      "status": "implemented | partial | not_found", "evidence": "where it is, or what is missing",
      "locations": [ { "path": "src/x.ts", "startLine": 10, "line": 42, "side": "RIGHT" } ] }
  ],
  "unclaimed": [ { "id": "U1", "change": "what the code does that nothing mentions", "locations": [] } ],
  "map": [
    { "id": "G1", "title": "short name of the concern", "order": 1, "skimmable": false,
      "note": "why it is skimmable (generated, rename, formatting), or what to read for", "locations": [] }
  ],
  "verify": [
    { "id": "V1", "what": "the spot and the question to settle", "why": "security | migration | public_api | concurrency | other",
      "locations": [] }
  ],
  "questions": [ { "id": "Q1", "question": "for the author", "locations": [] } ],
  "split": null
}
```
`split`, when proposed:
```json
{ "reason": "one or two sentences", "parts": [ { "title": "…", "groups": ["G1", "G3"], "summary": "one line" } ],
  "prompt": "a short instruction another agent can carry out" }
```
- `BriefParser` validates the structure, ids (unique, each kind with its own prefix), locations (relative paths, line rules as for findings), `order`
  (1…n with no gaps), `split.parts` (two or more, groups that exist and aren't split across two parts) and the size cap. It is lenient
  on case and whitespace in enums, as `FindingsParser` is.
- `BriefMap` (pure) maps each location onto `UnifiedDiff` hunks, and lists the hunks that no group covers.
- `.prpatrol/context/commits.json` (Decided 1) is written with the rest of the context.

### Contract v6 (`PromptRenderer`)
- The `pr.json` line is corrected, and `commits.json` is described.
- A **Change Brief** section, present when the run's brief is on:
  - Read the context. Then, **before reviewing**, write `.prpatrol/brief.json` as a temporary file renamed into
    place. Writing it again replaces it. The brief is for the human reviewer. It is not a verdict, and the review
    still covers the whole diff.
  - Claims: every change the description or a commit message says it makes. Mark each implemented, partial or
    not_found, judged from the code and never from another description. Give evidence for each.
  - The map: group every hunk by concern and give a reading order. Mark generated, mechanical or rename-only groups
    skimmable.
  - Verify yourself: the three to five places where a human's judgement matters most.
  - Questions: only what the code and context can't answer.
  - Split: propose one only when the pull request holds concerns that could be reviewed and merged separately, in
    order, each building and passing its tests alone, and splitting would make reviewing it materially easier. Size
    alone isn't a reason. `prompt` is a short instruction for the author's agent, with no more detail than an
    agent needs to carry out the rest.
  - Headless fallback: a `prpatrol-brief` fenced block in the final message.
- The brief is pull-request content passed through an agent, so it is untrusted too: shown as text and Markdown under
  the description's limits (SPEC §11).

### Harness, runs and storage
- Harness front-matter `brief: true|false`, defaulting to true. The harness editor's form shows it. The shipped Re-check template sets
  `false`. A home's existing Re-check harness isn't rewritten: Re-check asks for its harness by id, and the run turns the
  brief off whenever the harness is the re-check one.
- Run Options gains the switch (Decided 6), and the run records it (`RunRecord.brief: Bool?`).
- The brief watcher reuses the findings watcher on a second path. Each valid version updates the run's brief summary. The file is copied
  to the run's folder, redacted, with the findings.
- **Migration v14:**
  - `runs` gains `brief` (on or off), `briefState` (`none`, `valid` or `invalid`), `claimsNotFound`, `claimsPartial` and
    `splitProposed`. These let the list show its signal without opening files.
  - A `briefViews` table: `runId`, `itemId`, `seenAt`.
  - `heldPosts.kind` accepts `splitProposal`, and `reason` accepts `askFirst` (always held, whatever the gate).
  
  Every record is self-contained, for team mode (proposal 5).

### Interface
- **Overview → Brief**, at the top, for the newest brief (Decided 5):
  - the overview
  - claims, with not found and partial first
  - the change map in reading order, skimmable groups folded, then the "Not in the agent's map" group (Decided 3)
  - unclaimed changes
  - verify yourself, each with a seen mark
  - questions
  - the split proposal, if any
  
  Each item with locations expands into their hunk excerpts, with Open on GitHub (new side only) and Open in Editor
  while the worktree exists. While the run is still going, the Brief says "Review still running". Before a brief
  arrives it says "Writing the brief…". When a run had none, the Brief offers Review.
- **Seen.** Expanding a verify-yourself item writes a `briefViews` row.
- **Approve's tooltip** adds "Not yet looked at: V2 (migration), V4 (concurrency)" from the brief of the current
  content. Nothing else about Approve changes.
- **Rows.** A line "2 claims not found", "split proposed", or both (Decided 5). No section or sort changes.
- **Findings tab.** "From the brief" entries (Decided 7).

### Posting
- `PostingPlanner` takes the run's brief when it is valid and the pull request isn't the user's own:
  - "Description vs. code": each not_found or partial claim, with its source and evidence.
  - "Questions for the author".
  
  Both come after the findings sections, with the triage choices applied and repeats skipped (Decided 8).
- **New brief entries are new content.** A plan with no new findings but with new brief entries still makes a review: a
  comment review with the summary and those sections. It follows the post mode, the gate and the head-moved check, as
  findings do. A run that posted only brief entries counts as reviewed, as one with findings does.
- Queue Autopilot's safeguards (mentions and links) apply to these sections and to the split comment, through
  `CommentRenderer`.

### Split proposal kind (`splitProposal`)
- Conforms to Queue Autopilot's held-post kinds protocol:
  - **Row:** "Split into 3 proposed".
  - **Preview:** the comment exactly as it will be posted.
  - **Post:** `POST …/issues/{n}/comments`, then a poll of the repository. Head check: the pull request's
    fingerprint must equal the brief's. Otherwise the item says it is from an earlier version, Post All skips it, and
    Post asks first.
- **The comment:**
  - heading "Suggested split into a stack"
  - the reason, and the parts as one line each
  - a folded "For your agent" block holding `split.prompt` in a fenced block
  - the attribution footer and a hidden marker
- Always `reason: askFirst`, whatever the gate. Autopilot never posts it. Life cycle: Decided 9.
- `GitHubClient.createIssueComment(_:on:)`, with the mock recording it.

### Split into Stack (`SessionKind.split`, `.prpatrol/split.md`, branch-session contract v5)
- **Offered** in the Brief of the user's own open pull request when:
  - the brief of its current content proposes a split
  - its head is in the repository itself (Decided 12)
  - no pull request is stacked on its branch
  - it has no session
  
  Otherwise the button is disabled and says why. ⌥-click opens Run Options (tool, model, effort, context).
- **Worktree and push.** A branch worktree prepared as a fix session's is. The `git push` deny rule is lifted as for other
  branch sessions. Before the start, PR Patrol checks that the new branch names are free on the remote (Decided 10).
- **The agent is given:**
  - the proposal (reason, parts, groups and their locations)
  - #N's head when the session started
  - the exact push commands:
    - #N's branch: `--force-with-lease=refs/heads/<branch>:<head>`
    - each new branch: `--force-with-lease=refs/heads/<branch>-part-<k>:`, so it must not exist yet
- **The agent's steps:**
  1. A short grill: the parts, their order, what goes where, and whether each must build and pass tests alone. One
     question at a time, each with a recommendation, as fix sessions do.
  2. Build: part 1 by rewriting #N's branch, then each next part as a new branch on the one before.
  3. Check that the top part's tree equals the starting head (`git diff --quiet <head> <top>`), and stop for the user
     if it doesn't.
  4. Write `.prpatrol/split.json`: for each part, its branch, title, description and pushed head, plus #N's new title
     and description.
  5. Push, bottom up, once the user agrees.
- **When the session ends**, PR Patrol reads `split.json` (validated and size-capped), fetches the branches into the
  mirror and checks:
  - each branch is on GitHub at its stated head
  - each part builds on the one below it
  - the trees are equal (Decided 11)
  
  Then the **Create Stack** sheet lists each new pull request (title, base, draft state, editable description) and #N's
  new title and description (editable), with any warnings. A session that ended without `split.json` shows nothing
  and says which branches it pushed.
- **Create**, bottom up:
  1. `POST …/pulls` for each part, with `base` the branch below, `draft` as #N, and the description followed by "Part k of
     n, split from #N".
  2. Then `PATCH …/pulls/{N}` with #N's title and description, followed by the list of new pull request numbers.
  3. A poll of the repository, so the stack forms in the list.
  
  On a failure, creation stops. The sheet shows GitHub's words and what was created, and offers Retry for the rest. Nothing is
  closed or deleted.
- `GitHubClient.createPullRequest(head:base:title:body:draft:in:)` and `updatePullRequest(_:title:body:)`, both recorded by the mock.

### Configuration (SPEC §4, README)
No new configuration keys. The harness front-matter gains `brief`, and Run Options the switch. Split into Stack
needs no setting: Create is the opt-in.

### Team-mode constraint
The brief stays in the run's folder and summary columns. Seen marks are `briefViews` rows, and proposals are
`heldPosts` rows. All are self-contained and serialisable (proposal 5).

## SPEC edits (outcome level, made in Phase 1)
- **§1.** Each full review also writes a Change Brief: claims against code, a reading map, the places to verify, questions,
  and a split when one is worth it. Add to the list of PR Patrol's own changes to a pull request:
  - Create on a Split into Stack sheet, which opens the new pull requests and updates the original's title and
    description
  - posting a split proposal, which takes a click
  
  Reconcile this with Queue Autopilot's edits to the same paragraph.
- **§6.** The scratch area also holds the pull request's commits (id, author, date, message), capped with a note.
- **§7.1.** A harness says whether its reviews write a brief, on by default. The shipped Re-check doesn't, and a re-check
  run never does.
- **§7.2.**
  - The contract asks for the brief first, in its own file, and lists what it holds and when to propose a split.
  - The headless fallback block for it.
  - A bad brief is shown with its reason and never holds up the findings.
- **§7.4.** A new **Split into Stack** paragraph, covering:
  - when it is offered and refused
  - the short grill
  - part 1 on the original branch and the others stacked above
  - the push commands and leases
  - the tree check
  - `split.json`
  - the Create Stack sheet, its writes, and stopping on a failure
- **§8.1.**
  - On someone else's pull request, claims not found or partial, and questions for the author, go in the review body,
    follow the post mode and the gate, and aren't repeated.
  - New brief entries alone make a review.
  - Never on the user's own pull requests.
- **§8.5 (new).** Split proposals: a conversation comment with a short prompt for the author's agent. It always waits in
  Ready to Post for a click, whatever the gate. A later proposal supersedes it, and one with no split closes it.
- **§11.**
  - Overview's Brief, with in-place excerpts, the group of hunks not in the map, staleness, and seen marks.
  - The row line.
  - Approve's tooltip.
  - Run Options' Change Brief switch.
  - The Findings tab's "From the brief".
  - Ready to Post's split proposals.
- **§12.**
  - Split into Stack pushes new branches named by PR Patrol, with a lease that refuses an existing one.
  - PR Patrol creates pull requests and edits the original's title and description only on Create.
  - The brief is untrusted output and is shown under the description's limits.
- **§13.** Brief validation, location mapping, split checks and the new GitHub writes are tested.
- **§14.**
  - The brief is on by default.
  - Split proposals are always held, an exception to acting by default.
  - Splits create pull requests only on a click.
- **§15.** Add Split into Stack for a pull request with others stacked on it.

## Phase 1 results (2026-12-08)

### What landed on `main` since `8e6d639`
Queue Autopilot's Phase 1 only: SPEC at outcome level, its baseline queries, and verified agent flags. None of its
code. So, for this build:
- **SPEC** already describes Ready to Post, the gate and the posting safeguards. The edits above were made around
  Queue Autopilot's (§1's list of PR Patrol's own changes and its "acts by default" note, §8.1, §11's Ready to Post,
  §14), and §8.5 is new.
- **Safeguards** (mentions and links) aren't built. The brief's sections and the split comment go through
  `CommentRenderer` like everything posted, so they get the safeguards when Queue Autopilot adds them there. Until
  then they get today's cleaning (no hidden markers from agent text).
- **The dependency** (`heldPosts`, the kinds protocol, Ready to Post): still not on `main` at Phase 1. If that holds
  at Phase 4, it is built as "Posting and the gate" of `QUEUE-AUTOPILOT-PLAN.md` specifies, with only the
  `splitProposal` kind, as its own commit, in its own migration (the next free number after v14, since Queue
  Autopilot holds v13; at Phase 4 that was v16, see Numbers). The gate is left out: it needs Queue Autopilot's `autopilot` configuration, and brief sections
  follow the post mode alone until it exists. `RunRecord.trigger` is in Queue Autopilot's "Runs" section, and nothing
  in this plan reads it, so it is left to Queue Autopilot.

### Numbers
Confirmed against `main` (`941f2ff`), `QUEUE-AUTOPILOT-PLAN.md` and every `*-plan` branch (`closed-loop-plan` has no
commits and no plan file yet): review contract **v6**, branch-session contract **v5**, migration **v14**, kind
**`splitProposal`** with reason **`askFirst`**. Checked again before Phase 2 and Phase 6, since proposal 4's plan is
being written and may claim the branch-session contract.

Checked again at Phase 4: `main` still at `941f2ff`. `closed-loop-plan` now has its plan (`a50ee2e`), which holds
review contract v7, branch-session contract v6 and migration v15, and Ready to Post kinds `reply` and `resolution`.
`house-standards-plan` has no commits and no plan file. So the Ready to Post foundation takes **migration v16**, the
next number no plan holds. (The closed-loop plan expected the foundation might take v15 and offered to move to v16;
taking v16 instead leaves its numbers as they are. Its v15 alters `heldPosts`, so in code it has to be registered
after v16. GRDB applies migrations in the order they are registered, not by name.)

### GitHub writes, on the sandbox (details in `docs/agent-cli-notes.md`, "GitHub writes and git forms for Change Brief")
- With the token PR Patrol uses (gh's OAuth token, scopes `gist, read:org, repo, workflow`): creating a pull request as
  a draft (#4) and not (#5), editing #4's title and description, and a conversation comment on #4 all worked. A second
  pull request for the same head and an unknown base both give 422 "Validation Failed", told apart only by `errors[]`.
- Fine-grained tokens: GitHub's permissions list puts creating and editing a pull request under **Pull requests:
  write**, and a conversation comment under **Issues: write** or **Pull requests: write**. Not tried with such a token.
- Setup's repository check (Settings → Repositories → Check access) now reads a classic token's scopes and says when
  `repo` is missing; for a token whose permissions GitHub doesn't list, it names Pull requests: write.
- Left open on the sandbox: #4 "Write probe" and #5 "Bulk import and pricing rules" (270 lines, two separable
  concerns, a description claiming that negative quantities are rejected and that the import is one transaction,
  neither of which the code does). #5 is Phase 8's pull request.

### Baseline
Read-only queries of `~/PRPatrol/state.sqlite` (migration v12): it holds only the sandbox's pull requests, all the
owner's own, none approved and none over 600 changed lines, so **there is no baseline on this machine**. Run these
on the work machine before turning the brief on there (`sqlite3 "file:$HOME/PRPatrol/state.sqlite?mode=ro"`):

```sql
-- Approved pull requests of others (anyone's approval or GitHub's decision), and how many PR Patrol reviewed at their
-- final head and at their final content (a rebase keeps the content).
select count(*) as approved,
       sum(lastReviewedSha is not null and lastReviewedSha = headSha) as reviewedAtFinalHead,
       sum(lastReviewedFingerprint is not null and lastReviewedFingerprint = diffFingerprint) as reviewedAtFinalContent
from prs where isMine = 0 and (reviewDecision = 'APPROVED' or exists (
  select 1 from json_each(json_extract(detail, '$.reviews')) where json_extract(value, '$.state') = 'APPROVED'));
-- Others' pull requests over 600 changed lines: hours from eligible to the user's first approval, and to anyone's.
select p.repo, p.number,
       json_extract(p.diffSummary, '$.additions') + json_extract(p.diffSummary, '$.deletions') as changed,
       round(((select min(json_extract(value, '$.submittedAt')) from json_each(json_extract(p.detail, '$.reviews'))
               where json_extract(value, '$.state') = 'APPROVED' and lower(json_extract(value, '$.author')) = lower(r.viewerLogin))
              / 86400000.0 + 2440587.5 - julianday(p.eligibleSince)) * 24, 1) as hoursToMyApproval,
       round(((select min(json_extract(value, '$.submittedAt')) from json_each(json_extract(p.detail, '$.reviews'))
               where json_extract(value, '$.state') = 'APPROVED')
              / 86400000.0 + 2440587.5 - julianday(p.eligibleSince)) * 24, 1) as hoursToAnyApproval
from prs p join repos r on r.key = p.repoKey
where p.isMine = 0 and p.eligibleSince is not null
  and json_extract(p.diffSummary, '$.additions') + json_extract(p.diffSummary, '$.deletions') > 600
order by p.eligibleSince;
```
Review times are stored in milliseconds since 1970. Caveats as in Queue Autopilot's baseline: `eligibleSince` is
first stamped when an upgraded app first polls, and approvals made outside GitHub's review list aren't seen.

### For Phase 8
The run of the app uses a home of its own (`-prpatrolHome <path>`, one launch only), so this branch's migrations
never touch the real `~/PRPatrol/state.sqlite` before they are on `main` next to Queue Autopilot's v13. Every sandbox
pull request is the owner's own, so posting brief sections and split proposals (someone else's pull requests only)
can't be tried live from this account.

## Phase 2 results (2026-12-08)
- A location may leave out its lines, meaning every change the pull request makes to the file. The design only had
  line ranges; whole-file entries suit the map, whose groups are often whole files. SPEC §7.2 says so, and the
  contract tells the agent.
- Migration v14 holds the run columns and `briefViews` only. `heldPosts` isn't on `main`, so accepting `splitProposal`
  and `askFirst` waits for the Ready to Post foundation (Phase 4, its own migration).
- Ids are compared in upper case, so a split naming `g1` finds the group `G1`. Enumerated values accept any case,
  spaces or hyphens (`Not Found`, `public api`).
- The headless fallback reads the tagged block only when `brief.json` is missing, as for findings. A brief arriving
  while the run goes on updates the record in place; the launch now sets `running` in place too, rather than saving
  a copy read before an await, which could have undone a brief update.
- The harness editor has the switch, and its closing text and Preview follow it.
- The fake agent writes a brief when the prompt asks for one (`badbrief` writes an invalid one; `fallback` puts it
  in the final message).

## Phase 3 results (2026-12-08)
- Which brief is shown, whether it is stale, the row line and Approve's note are worked out in the core
  (`BriefStanding`), from two run records each overview now carries: the newest run that wrote a brief, and the
  newest that isn't a re-check. Without fingerprints, a different head counts as changed.
- Excerpts come from the diff the run's agent was given (`context/diff.patch` in the run's folder, captured before
  launch), so they match the brief's lines even after the pull request moves and while the review runs.
- The Brief is always first in Overview. With none, it says so and offers Review.
- A bad brief shows its reason in the Brief with "Ask the Agent to Fix It", and as a banner in the Terminal tab, as
  findings do. The request names `brief.json` and the Change Brief format.
- Approve's note is in its tooltip in Overview. The row menu's Approve has no tooltip to carry it (menu items show
  none), as with its other notes.

## Phase 4 results (2026-12-08)
- The Ready to Post foundation went in first, committed on its own (`7e46984`) so Queue Autopilot can rebase onto it:
  migration v16 with `heldPosts`, the kinds protocol, the `HeldPosts` actor, Ready to Post in the sidebar, the preview
  sheet with Post Anyway, and Post All. It carries only `splitProposal` and `askFirst`; no handler is registered until
  Phase 5. The gate and `RunRecord.trigger` aren't built: nothing here reads the trigger, and until the gate exists
  the brief's sections follow the post mode alone.
- A mismatch reads "**Not found in the code:**" or "**Partly found in the code:**", then "*Claimed in the
  description.*" or "*Claimed in commit `abc1234`.*" and the evidence. Any other source the agent gives is quoted as
  plain text, so it can't become a link or markup of its own.
- Repeats are read from the markers in the user's own review bodies on the pull request, from any run. A marker in
  someone else's review counts for nothing.
- Leaving an entry out is kept by its fingerprint, so a rewritten brief with the same text keeps the choice. Choices
  saved before this still load.
- A headless run with no findings but brief entries to post now waits to be posted, rather than closing as having
  nothing to say.
- A body too full for every entry now says "N more entries didn't fit", as brief entries can be among them.
- The mentions and links safeguards aren't built (they are Queue Autopilot's). The brief's sections go through
  `CommentRenderer` and get them when they land.

## Phase 5 results (2026-12-08)
- The comment numbers the parts, "1. **Title**: summary", without their map groups, whose ids mean nothing to the
  author. The instruction is fenced as `text` and capped on its own, so the body's overall cap never cuts its fence.
- The life cycle runs as every run ends, headless or in a terminal. A missing or invalid brief leaves proposals alone.
  A new proposal supersedes the waiting one even when it repeats the last one posted, and then no new item is made.
- "The same as the last one posted" is read from the posted item's run folder, since `heldPosts` is Queue Autopilot's
  schema and gained no column. If that run was deleted, a new item is made.
- The head check is the Brief's staleness rule: the run's fingerprint against the pull request's, else the heads.
- Post refuses a pull request that isn't open, and the user's own.
- Two additions to the foundation, for every kind: an item is posted once at a time (a double click, or Post during
  Post All, could otherwise send it twice), and a pull request closing or merging closes its waiting items. SPEC §11
  says the second.
- After posting, the app polls the item's repository, as after Approve.

## Phase 6 results (2026-12-08)
- Numbers checked again first. House Standards now has a plan (`8f52af3`): review contract v8 and migration v17, and no
  change to the branch-session contract. Closed-loop holds branch-session v6, so v5 is still this plan's, and taken.
- `split.json` lists the parts from the bottom up, each with branch, head, title and description. The first is the
  original pull request, so its entry carries the original's new title and description; there is no separate field.
  At most 10 parts. Titles are made one line, and titles and descriptions lose known token patterns.
- The proposal reaches the agent as `.prpatrol/context/split-proposal.json`, untrusted data like the rest of the
  context, with each part's branch name and the code its groups hold. `split.md` holds only PR Patrol's instructions.
- Whether the part names are free is asked with `git ls-remote` (recorded in `docs/agent-cli-notes.md`): when the Brief
  shows the button, so the disabled button can say why, and again at the start.
- The start head is pinned at `refs/prpatrol/split/<N>/start`, and the parts are fetched to
  `refs/prpatrol/split/<N>/part-<k>`. They go with the pull request's other refs.
- At the end, a part that isn't on GitHub stops Create until it is pushed and checked again. A head that differs from
  the file, a part not built on the one below, and a top part whose code differs from the original's are warnings.
- Until Phase 7's sheet, a split ready to create was only a notice.

## Phase 7 results (2026-12-08)
- The requests are the shapes Phase 1 tried on the sandbox: `POST …/pulls` with `head`, `base`, `title`, `body` and
  `draft`, and `PATCH …/pulls/{N}` with `title` and `body`.
- A new pull request's description ends "---", then "Part k of n, split from #N." The original's ends "Part 1 of n. The
  rest of the stack: #12 (part 2) and #13 (part 3)." The draft state is the original's when Create is clicked.
- The sheet lets the user edit the original's title and every description. A new pull request's title is shown as the
  session wrote it, as SPEC has it. What is already created can't be edited.
- With warnings, the button reads "Create…" and then "Create Anyway". A part that isn't on GitHub disables it, and
  "Check Again" runs the checks again.
- What Create has done is kept in `.prpatrol/split-created.json` beside `split.json`, so Retry and a sheet opened again
  carry on from there. One Create runs at a time per pull request.
- Not in the plan: until everything is created, the original's Brief offers "Create Stack…" to open the sheet again,
  since a sheet closed by mistake, or a quit, would otherwise lose it. SPEC §7.4 says so.

## Phase 8 results (2026-12-08)
The app, built from this branch, ran on a scratch home (`-prpatrolHome`, migrations v12, v14 and v16 applied) against
the sandbox repository, with Claude Code 2.1.339, headless reviews in `triage` post mode, and driven through macOS
accessibility scripting (screenshots were refused in this session, so what was seen is what accessibility exposes).

Exercised by running the app:
- **A big pull request whose description claims what the code doesn't do** (#5, 270 lines). A headless review with
  `deep-review` wrote a valid brief: both false claims (negative quantities rejected, one transaction) not found, the
  claim about tests partial, five map groups, three unclaimed changes, three verify-yourself places, one question, and
  no split. Overview showed the Brief in SPEC's order; the list row read "2 claims not found"; the Findings tab
  had no "From the brief" section, as it is the account's own pull request.
- **No split from the shipped harness.** The agent judged #5's two concerns not worth splitting, which the contract
  allows ("Size alone isn't a reason"). A second review with a harness that states a one-concern-per-pull-request rule
  proposed two parts, and the list row read "2 claims not found · split proposed".
- **Split into Stack through Create.** The button showed on #5 with its checks passed. The first session ended at
  Claude Code's trust question (Return picks "No, exit"), and the app said "…ended without writing split.json, so
  nothing was created. It pushed no new branches." In the second, Claude Code also asked to accept Bypass Permissions
  mode, which the owner answered. The agent opened with the parts and one question at a time with its
  recommendation, found the description's false claims itself and kept them out of the new descriptions, rebuilt
  `bulk-import-pricing` as the importer and `bulk-import-pricing-part-2` as pricing, passed the `git diff --quiet`
  check and each part's tests, wrote `split.json`, and pushed both with the contract's lease commands. Ending the
  session (⌘., then End Session) opened Create Stack with both parts and no warnings. Create opened #6 on
  `bulk-import-pricing` ("…Part 2 of 2, split from #5.") and updated #5's title and description ("…Part 1 of 2. The
  rest of the stack: #6 (part 2)."). The notice read "Created #6 and updated #5.", the next poll showed #5 as a stack
  of 2, the Brief read "Brief of 258f912 · changed since", and Split into Stack was disabled with "The brief of its
  current content proposes no split."
- Found and fixed: the sheet labelled part 1 "#5, updated" before anything was updated; it now says "to be updated"
  until Create has done it.

Not exercised by running the app, and why:
- Posting brief sections and split proposals from Ready to Post: both are for other people's pull requests only, and
  every sandbox pull request is this account's own. Covered by tests (`BriefPostingServiceTests`, `SplitProposalTests`,
  `HeldPostsTests`), and the comment endpoint by Phase 1's request on the sandbox.
- Create's warnings and second click, a failure and Retry, and Create Stack… after a closed sheet: covered by tests
  only. The verify-yourself mark: SwiftUI's disclosure didn't open through accessibility actions or synthesized clicks.
- Briefs from Cursor, Copilot and Grok Build.

Left on the sandbox: #5 retitled "Bulk CSV import of items" and rebuilt as part 1, and #6 "Pricing rules: bulk discount
tiers and tax rounding" on it, both open. Claude Code's `~/.claude.json` now trusts the scratch home's sandbox mirror
path, and the owner's `~/.claude/settings.json` has `skipDangerousModePermissionPrompt: true` from their answer.

## Phases
1. **Plan, spec and verification.** Done 2026-12-08.
   - Confirm the numbers (How to start the build).
   - The SPEC edits above.
   - Record the REST shapes, the lease form and the `git log` format in `docs/agent-cli-notes.md`.
   - On the sandbox repository, check that a conversation comment, a pull request creation (draft and not) and a title
     and description edit work with the token setup uses, and which fine-grained permissions they need.
   - Baseline from `state.sqlite`: the share of approved pull requests reviewed at their final head, and the time from
     eligible to approval for pull requests over 600 changed lines.
2. **Brief file and contract.** Done 2026-12-08.
   - `commits.json`
   - `BriefDocument`, `BriefParser` and `BriefMap`
   - contract v6
   - the harness flag, with Re-check off
   - the Run Options switch
   - the watcher, the headless fallback and artifact copying
   - migration v14 with the run summary columns
3. **Brief interface.** Done 2026-12-08.
   - Overview's Brief: excerpts, the "Not in the agent's map" group, staleness, the running and empty states.
   - Seen marks.
   - Approve's tooltip.
   - The row line.
   - Recovery for a bad brief.
4. **Posting.** Done 2026-12-08.
   - The planner's brief sections, and markers with repeat skipping.
   - Body-only reviews, and counting them as reviewed.
   - Own pull requests excluded.
   - "From the brief" in the Findings tab, and Preview.
5. **Split proposals.** Done 2026-12-08. The `splitProposal` kind, the comment, `createIssueComment`, and its life cycle.
6. **Split into Stack session.** Done 2026-12-08. The session kind and its preconditions, branch names, the prompt and branch-session
   contract v5, `split.json`, and the checks at the end.
7. **Create Stack.** Done 2026-12-08. `createPullRequest` and `updatePullRequest`, the sheet, creation bottom up, failure and Retry,
   and the poll.
8. **README, spec check, full test run, build, and a run of the app** against the sandbox repository. Done 2026-12-08:
   - A big pull request with a description that claims a change it doesn't make.
   - A split proposal posted from Ready to Post.
   - A Split into Stack session on one of the owner's own sandbox pull requests, through Create.

At the end of each phase: `make build`, `make test`, commit and a short report. Phases 5–7 can be cut without touching
1–4. At the end, fast-forward `main` locally. Don't push.

## Tests (Swift Testing, `PRPatrolCoreTests`)
- **Parser.**
  - A valid brief.
  - Each structural error, each with its message.
  - Enum leniency.
  - The size cap.
  - The split rules: two parts at least, real groups, no group in two parts.
  - The fallback block.
- **Map.**
  - Locations onto hunks, both sides.
  - Outside the diff.
  - Uncovered hunks listed.
  - A rename-only file.
- **Context.** `commits.json` from a test mirror: order, the caps and their note.
- **Contract v6.** The brief section appears only when the brief is on, and never for the re-check harness. The `pr.json`
  line is corrected.
- **Runs.** The summary columns from a brief. A later rewrite replaces them. A bad brief leaves findings postable.
- **Posting.**
  - Sections on others' pull requests, none on the user's own.
  - Triage exclusions honoured.
  - Repeats skipped by marker, and only markers on the user's own reviews are trusted.
  - Brief entries alone make a review.
  - The gate holds them.
  - Safeguards applied.
- **Split proposal kind.**
  - Created on run end.
  - Superseded by a later proposal, closed by a later brief without one.
  - No new item for the same prompt.
  - Always held with the gate off.
  - The head check.
  - The comment's shape.
- **Split into Stack.**
  - Refused for a fork, for a pull request with others stacked on it, without a current proposal, and with a session open.
  - Branch names, and a name that exists on the remote.
  - The push commands and their leases.
  - The end checks: a missing branch, a wrong head, a part not on the one below, unequal trees.
- **Create Stack.**
  - Order and bases.
  - Draft state copied.
  - Bodies with the "Part k of n" line.
  - #N updated last.
  - A failure stops creation, and Retry creates only the rest.
  - Nothing closed or deleted.
- **Approve tooltip.** Unseen items, and only from a brief of the current content.

## Risks
- **Anchoring.** A brief written first may steer the review toward what it says. The contract says the brief is a
  reading aid and the review covers the whole diff. The Phase 1 baseline and later finding counts per run will show
  whether reviews got narrower.
- **False "not found" under the owner's name.** Evidence is required. The posted wording says the code was checked, not that the
  author is wrong. Triage, the gate and own-PR exclusion are the controls.
- **Cost.** Every full review writes a brief: more tokens and time. The harness flag and Run Options switch turn it
  off.
- **Rewriting #N's branch.** It loses nothing only if the tree check holds. The lease protects a branch that moved, and
  approvals on #N may be dismissed by GitHub's rules, as for any push.
- **New GitHub writes.** Creating pull requests and editing a description are new. Both happen only on one click, with
  everything shown in the sheet first.

## Verification: how we'd know it worked
Compare with the Phase 1 baseline after two weeks:
- the share of approved pull requests reviewed at their final head
- the time from eligible to approval for pull requests over 600 changed lines
- how many claims were not found or partial, and how many of those the owner left out in triage, as a noise check
- split proposals posted, and how many of those pull requests were then split or replaced

## Not in this round
- Split into Stack for a pull request with others stacked on it, or whose head is in a fork.
- Creating split pull requests on someone else's behalf. Their agent does it from the comment.
- A brief-only run without a review, and a full diff viewer in the app.
- Posting the change map, the unclaimed changes or verify-yourself to GitHub.
- Closed-loop rounds (proposal 4), house standards (3) and team mode (5).
