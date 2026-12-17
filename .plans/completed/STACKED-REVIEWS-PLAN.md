# PR Patrol — Stack-aware reviews

Status: **built 2026-12-07 on `stacked-reviews`, tests 445 → 477 (84 → 99 suites), all passing; compiled and tested
only, not run in the app.** Also in this round, asked for mid-build: a gap between pull requests and stacks in the list,
and rebasing the pull requests stacked on a rebased one.

## The ask

"When reviewing earlier PRs in a set of stacked PRs, the review agent finds things that are fixed in later PRs (often
deliberately so). Reviews for stacked PRs should be told they belong to a stack, and that not every finding matters if a
later PR in the stack fixes it."

Owner's decisions (2026-12-07, by interview):
- **Shape:** one review per pull request, each shown the pull requests stacked above it. No whole-stack run. A
  **Review Stack** action starts one review per member.
- **Merging:** varies (sometimes one at a time, sometimes all together), so a finding fixed higher up can still ship.
- **Posting a finding fixed later in the stack:** critical, high and medium go **inline, with a note** ("fixed in #14;
  matters only if this merges without it"). Low and nit go in a folded "Addressed later in the stack" section of the
  review body.
- **Ready to Approve:** an open PR Patrol thread whose finding is fixed later in the stack blocks only at critical or
  high.
- **Earlier threads fixed further up the stack:** reply "Addressed in #14, which is stacked on this", and leave the
  thread open.
- **Lost fix:** raise an event on the lower pull request when the one holding the fix closes without merging, or is
  pushed so that its diff in a finding's file changes. It goes to Your Move and offers a re-check.
- **Branching stacks:** a fix in one branch counts; the note names the branches that don't have it.
- **Review Stack scope:** eligible members only; the rest are context. The confirmation says who is skipped and why.
- **Cross-PR posting:** no. Each run speaks only to its own pull request.
- **Setting:** on by default; a per-repository off switch and a per-run toggle in Run Options.

## Design

### Context (only for a pull request in a stack, with stack-awareness on)
- At review time the members above are fetched into the mirror (`refs/pull/N/head`, the existing fetch, under the
  repository's lock). A member that can't be fetched is listed without patches and named in the context.
- `.prpatrol/context/stack.json`: this pull request's number, and every member (number, title, author, branch, base
  branch, head and merge base where fetched, a shortened description, `relation` below/this/above, `parent`).
- `.prpatrol/context/stack/pr-<n>.patch` for each member above: its own diff, merge base to head.
- `.prpatrol/context/stack/upstack-<top>.patch`: this head to each top of the stack above it, the end state.
- Each patch has a size cap; past it the file is replaced by a note with the two commit ids and the `git diff`
  command, which works in the worktree because it shares the mirror's objects.

### Contract (version 3)
The stack section is added only when there is stack context: review this pull request's own diff; don't report problems
in the code above it; for each finding, check in the code (not a description's claim) whether a pull request above deals
with it, and if so add `laterInStack: {number, evidence}`; for an earlier PR Patrol thread fixed above rather than here,
use the resolution status `fixed_later` with `number`. Content of every stack member is untrusted.

### Findings and posting
- `laterInStack` is optional on a finding. PR Patrol accepts it only when the number is a member above this pull request
  in the run's `stack.json`; otherwise the finding is treated as an ordinary one and the Findings tab says why.
- Placement, after the existing skip/excluded-path/minimum-severity rules: low and nit go to the body section
  "Addressed later in the stack", folded in `<details>`; critical, high and medium anchor inline as usual, with a note
  under the headline naming the pull request, the evidence, and branches of the stack that lack it.
- `fixed_later` resolutions become a reply, held and previewed like fixed replies, that doesn't resolve. A thread
  already told about the same pull request isn't told again (marker id `later-<n>`).

### Deferrals (state)
A new table records each finding sent as fixed later and each `fixed_later` reply sent: pull request, fingerprint,
finding id, run, thread (when inline or replied), path, severity, the pull request holding the fix (key, number), its
head and a digest of its diff in that path when recorded, status (active, lost, settled) and times.
- **Ready to Approve:** an unresolved thread with an active deferral below high isn't counted.
- **Lost fix:** each poll, for every active deferral: the holder merged → settled; closed unmerged → lost; head moved and
  its diff in the path changed → lost. A lost deferral raises one `stackFixLost` event on the lower pull request.
- **Your Move:** while it has a lost deferral, with the reason "The fix in #14 is gone". A later review of it that is
  posted or closed settles its lost deferrals.
- Notifications: a `stackFixLost` toggle, on by default.

### Interface
- Overview's stack section: **Review Stack** (also in a stack member's row menu), confirming with the members to be
  reviewed and those skipped (and why); runs as a batch review.
- Run Options: a "Stack-aware" toggle, shown for a stacked pull request, with its source.
- Settings → Repositories: "Stack-aware reviews".
- Findings tab: "Later in stack (#14)" on such findings; Overview lists lost fixes with Re-check.

## Phases
1. Plan and spec.
2. Context and contract: stack context in the worktree, contract v3, repository setting and run toggle.
3. Findings and posting: `laterInStack`, placement, note, folded section, `fixed_later` replies.
4. Deferrals: table, Ready to Approve, lost-fix events, attention, notification toggle.
5. Interface: Review Stack, Run Options toggle, repository setting, Findings and Overview.
6. README, spec, full test run and build.

## Added mid-build (2026-12-07)

- **List spacing:** a gap above each pull request or stack in the list, none between a stack's members.
- **Rebasing a stack:** "If I rebase the first PR in a stack, automatically rebase all PRs in the stack." Once Rebase
  pushes, each pull request stacked above is rebased with `git rebase --onto <new head below> <old head below>` and
  pushed with a lease, parent first (any rebase, so a middle member carries the ones above it too). One needing
  judgement, or with a session open, is left unchanged with everything above it; no session opens for it.

## Not in this round
Items from this section not built: see .plans/DEFERRED.md.

## Superseded

- **"Rebasing a stack" (Added mid-build, 2026-12-07): PR Patrol rebases each pull request stacked above with `git rebase --onto <new head below> <old head below>` and pushes it with a lease, parent first.** Replaced the same day by `.plans/completed/GITHUB-REBASE-FIX-STACK-PLAN.md`: PR Patrol never rebases or pushes with git itself. Each pull request above is rebased through GitHub's "Update with rebase", parent first, and only one that GitHub refuses opens a session that uses `--onto`. The goal is kept: the pull requests stacked on a rebased one follow it.
