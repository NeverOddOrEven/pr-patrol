# PR Patrol: five proposals for the AI-era pull request

## Context

**Why this exists (from the owner, 2026-12-08).** The main reason is that the review queue is overloaded. The team is small and moves fast. Authors are humans driving local agents, mostly Claude Code. Diffs are big and AI-written, and stacking is heavy. Invited contributors from the same org don't know the codebase well, so their PRs need review that also teaches them our standards. PR Patrol is a single-user tool today, to be shared with the team soon. Every guardrail is negotiable, and each proposal is judged on its merits.

**Desired outcome.** The owner's attention is the scarce resource. PR Patrol should spend it only where human judgment is needed: the agent should be done before the owner arrives, the owner should understand a diff faster, and fewer review round-trips should come back to them.

## What PR Patrol covers today, by lifecycle stage

| Stage | Today | Gap against the new bottlenecks |
|---|---|---|
| Discover and triage | Label-gated eligibility, Your Move / Waiting / Done, unseen badge, size and age per row | Nothing starts until the owner clicks. No risk ordering. Every PR gets the same treatment. |
| Understand | The diff, stack context and the agent's summary | Nothing helps the human understand a 1,500-line AI diff, check it against its description, or see where to look. |
| Review | Strong: orchestrated harnesses, isolated worktree, steerable terminal, anchoring, dedupe, dismissals, triage/pending, stack-aware findings | Generic harness. No team standards or memory. Tone is the same for a veteran and a newcomer. |
| Feedback round-trips | Thread tracking, re-check of earlier findings (manual), one-click reply/resolve, Fix Feedback on own PRs | Re-check is manual. No help answering an author's pushback. No hand-off to the author's agent. No reply/resolve after a fix session. |
| Approve and land | Ready to Approve, one-click Approve, GitHub rebase, stack rebase, Fix Stack | No team-visible signal that a PR was actually reviewed at its current head. |
| Team | None (single user) | Two teammates' instances would double-review, double-post and drift apart in standards. |

## The new bottlenecks (evidence)

- **Queue latency, not reading speed.** LinearB, 8.1M PRs, Dec 2025: AI PRs wait 4.6× longer to be picked up, then are reviewed 2× faster ([link](https://linearb.io/resources/engineering-benchmarks-report)). Faros, Apr 2026: median time to first review +157%, time in review +442%, PR size +51% ([link](https://www.faros.ai/blog/ai-engineers-faster-delivery-slower)).
- **Comprehension and rubber-stamping.** "On Autopilot?" (arXiv 2601.13754, Jan 2026): about 80% of non-owner AI PRs merged with no explicit review. Faros 2026: 31% more PRs merged unreviewed. Agent-PR descriptions that badly mismatch the code are rare (about 1.7%), but 45% of those claim changes that aren't in the code (arXiv 2601.04886). Anthropic RCT, Jan 2026: comprehension was 17% lower with AI help ([link](https://www.anthropic.com/research/AI-assistance-coding-skills)).
- **AI review noise.** 16.6% of AI suggestions are adopted, against 56.5% of human ones (arXiv 2603.15911). 56% of CodeRabbit comments are rejected, mostly as false positives or redundant (arXiv 2607.03316). Knowledge-transfer feedback came only from humans (2603.15911).
- **The tail.** AI review raised PR closure time from 5h52 to 8h20 in one industrial study (arXiv 2412.18531). Where the loop worked (Atlassian RovoDev), cycle time fell 30.8% (arXiv 2601.01129).

## Proposals, in recommended order

### 1. Queue Autopilot: start reviews before I get there (M)
*Attacks the main pain: pickup latency.*
- **Settle-and-stale rule** (opt-in per repository, thresholds configurable). An eligible PR with no push for **4h** that hasn't been reviewed within **24h** of becoming eligible gets an automatic headless review. The diff fingerprint already ignores a rebase, so a rebase doesn't reset the settle clock.
- **Automatic reviews post by default** (owner's decision, 2026-12-08). Findings go up inline as soon as the run validates. A **manual gate** setting, global or per repository and off by default, holds them instead in a **Ready to Post** queue for one-click approval, singly or all at once. Today's posting rules still apply: dedupe, severity and inline cap, and the head-moved check, where an automatic review that finds the head has moved holds its findings rather than posting.
- **Auto-post safeguards**, because an unattended agent may have read injected instructions and posts under the owner's name:
  - Strip `@mentions`.
  - Keep only https links.
  - An optional confidence floor below which findings go to the queue rather than posting.
  
  This changes the improvements plan's principle "anything new that could post without me defaults to held": SPEC §1 and §14 need a line saying so.
- **Auto re-check.** A reviewed PR that is pushed to, then settles, gets the "Re-check earlier findings" harness automatically. Its fixed-thread replies and resolutions follow the same post-or-gate setting.
- **Sweep in a handful of clicks.** "Review N unreviewed" in Your Move, the menu-bar item and the digest notification opens the existing batch confirmation, preselected with what is settled and unreviewed.
- **Risk-ordered Your Move.** Rows sort by the worst severity found, then size, then age. A row says "autopilot posted 3 high", "3 high ready to post" (gate on) or "autopilot: nothing found".
- **Budget.** A daily cap on automatic runs. Runs use the existing headless queue and `maxConcurrent` and obey the power policy.
- **Guardrail.** Unattended agents get full shell access on contractor code. Autopilot runs should default to the existing `restricted` permissions mode. The dedicated-user or sandbox item in "Not built" becomes the next security step.
- **Reuses:** `Sync/EventDiffer.swift` and `PollScheduler.swift` (eligible and updated events give the settle clock), `Runs/RunCoordinator.swift` (queue), batch reviews, triage holding, `Sync/Attention.swift` (Your Move).
- **Spec:** removes "automatic review of new pull requests" from Not built. Adds the auto-post default and the manual gate.

### 2. Change Brief: understand a big AI diff in minutes (M)
*Attacks comprehension, rubber-stamping and oversized PRs.*
- **Contract extension.** `findings.json` gains a `brief`:
  - **Claims vs. code:** each claim in the description or commits marked implemented, partial or **not found**, with evidence. This catches phantom changes.
  - **Unclaimed changes:** what the code does that the description doesn't mention.
  - **Change map:** hunks grouped by concern with a **reading order**. Mechanical or generated groups are marked skimmable.
  - **Verify yourself:** the 3–5 spots where human judgment matters (security boundaries, migrations, public API, concurrency).
  - **Questions for the author.**
- **UI.** A Brief section at the top of Overview, linked to hunks. Approve's tooltip lists "verify yourself" items not yet opened.
- **Oversize → stack.** When a PR is too big or mixes several concerns, the brief proposes a split into a stack. On others' PRs this can be posted as a comment for the author's agent to carry out. On the owner's own PRs, a **Split into Stack** branch session carries it out, reusing the branch-worktree, stack and GitHub-rebase machinery. PR Patrol would create the new PRs itself: a new GitHub write, opt-in.
- **Reuses:** `Harness/PromptRenderer.swift` (versioned contract), `Posting/Findings.swift` (validation), `Fix/StackFixPrompt.swift`, `Git/StackContext.swift`. Named "Change Brief" to avoid a clash with the Run Options "Briefing".

### 3. House Standards that learn from my adjudication (M–L)
*Attacks review noise and teaching outside contributors. This is review-adjacent scope; the evidence above shows noise and lost knowledge transfer drive rejected AI comments.*
- **A playbook per repository.** Rules with ids, rationale and exemplar links to code. It goes into every review's context as data, outside the PR's reach, and comments cite it ("House rule R12, see how `refund.go:40` does it").
- **Learning loop, always proposed and never auto-applied:**
  - "Dismiss everywhere" turns a dismissal into a suppression rule.
  - Edits to a finding's wording before posting are kept as tone examples.
  - When human reviewers make the same comment repeatedly across tracked threads, that becomes a proposed new rule.
- **Author familiarity, derived and not asked.** From the mirror's history, count the author's prior commits in the repository and on the paths touched. Authors new to the repository or the area get **mentor rendering**: why it matters, the rule and an exemplar. Regulars get terse comments. Same-org invitees look like members to GitHub, so mirror history is the signal, with a per-author override.
- **Acceptance metrics** per rule and category: fixed vs. rejected vs. dismissed. Noisy rules get pruned. This covers "harness metrics" from Not built.
- **Reuses:** dismissals and fingerprints (`Posting/PostingPlanner.swift`), `Posting/CommentRenderer.swift`, `Git/MirrorManager.swift`, `Git/ReviewContext.swift`.

### 4. Closed-loop rounds: stop being the relay (M)
*Attacks the post-review tail.*
- **Agent-ready hand-off.** Each posted review carries a folded "For your agent" block: a self-contained fix brief with locations, recommendations and acceptance checks, which the author pastes into Claude Code. Where a repository runs the Claude Code GitHub Action, an opt-in "Hand to @claude" also posts the brief. The trigger syntax must be verified against Anthropic's docs and recorded in `docs/agent-cli-notes.md` before building. Teammates running PR Patrol consume the same block through Fix Feedback.
- **Pushback adjudication.** When an author replies to a PR Patrol thread ("won't fix because…", "done in abc123"), a short headless pass checks the reply against the code and drafts one of: resolve with thanks, counter with evidence, or concede and dismiss. Drafts go to a **Replies** queue: send one, or send all. This covers "reply assist" from Not built.
- **Cheaper re-checks.** Pass the inter-diff since the last review to harnesses (Not built), driven by #1's settle clock.
- **After my own fix session,** draft replies and resolutions for the threads it addressed, held for one click (Not built).
- **Ping-pong limit.** After N rounds on one thread without convergence, Your Move says "talk to the author".

### 5. Team mode: DEFERRED to its own planning session
*Scope expansion: the owner plans to share soon, and per-instance features break once several instances watch the same repositories.*
- **Direction (owner, 2026-12-08).** A **PR Patrol backing service**, not the repository used as a database. It is a different scope and gets a separate, more rigorous planning session.
- **To be shared through it:** harnesses, house standards (#3), watched repositories and autopilot rules, and a team queue view.
- **Open decisions for that session:**
  - Who runs automatic reviews: a shared runner, claim-then-review, or assigned reviewer only.
  - Whose identity automatic comments post under: a bot or GitHub App, the runner's account, or a split between the two.
  - Whether a "reviewed at this head" status goes on GitHub, and whether it is required, informational, or not posted at all.
- **Constraint on #1–#4 meanwhile:** keep their new state (autopilot rules, Ready to Post queue, house standards, reply drafts) in self-contained, serialisable records, so it can move to the service later without reshaping.

### Owner request: PR Patrol supplies a harness's opening and closing (S)
*Added by the owner on 2026-12-08, prompted by a custom harness of theirs built from "Deep review". Every custom harness repeats the same opening section and the same last line. Both are PR Patrol's business, not the harness author's.*

**Today.** The prompt is the harness body, then `---`, then the contract (`PromptRenderer.render`). Every shipped template hard-codes its own opening and closing in its body (`HarnessTemplate.swift`), so a harness copied from "Deep review" carries both.

**The change.** A harness body is only the custom middle. PR Patrol supplies three parts around it:
- **Header**, before the body:
  ```
  # Review this pull request

  You are the orchestrator of a code review. Read `.prpatrol/context/pr.json`, `files.txt`,
  `diff.patch` and `threads.json` before anything else.
  ```
- **Footer**, after the body: `In a session without me, or once I'm satisfied, write the findings file described below.`
- **Contract**, after the footer as now, behind `---`.

So the prompt becomes header + body + footer + `---` + contract.

**Implementation:**
- **Rendering.** `PromptRenderer` exposes `header`, `footer` and `contract(_:)` as separate pieces, and `render` joins them. The header and footer are app-owned text, so `contractVersion` goes from 3 to 4. That way a run's record shows which wording it got. Every caller (runs, Run Options briefing, Preview) already goes through `render`, so all of them stay consistent.
- **Shipped templates lose their own opening and closing:**
  - **Reconcile then adjudicate:** the H1 and orchestrator line go, and so does the last sentence of §5. "Show me the adjudicated list and wait if I want to discuss it." stays.
  - **Single reviewer:** keeps only the review and self-check instructions.
  - **Re-check:** its H1 becomes a section heading under the header ("## Re-check earlier findings only").
- **Editor** (`HarnessEditor` in `HarnessesView.swift`). One column, top to bottom, all in the same monospaced editor style:
  1. A read-only **header** editor, sized to its text.
  2. The editable body editor, taking the remaining space.
  3. A read-only editor holding the **footer** and the **contract**. The contract is rendered with the sample pull request, as Preview does. Its height is capped and it scrolls.

  Both read-only editors are greyed: muted text on a secondary background. Each is labelled "Supplied by PR Patrol · not editable". Text stays selectable for copying. Find/Replace acts on the body only.
  - `CodeEditor` gains an `isEditable` flag.
- **Existing harnesses on disk** may already repeat the header or footer, such as your custom one and a seeded "Deep review". The check is a whitespace-normalised match: a body that starts with the header or ends with the footer. The footer match also accepts the variant "…write the findings file as described below.", which is how your own custom harness ends (on its own line, after a fenced block). A seeded "Deep review" ends with the shipped wording at the end of its §5 paragraph. A match shows a banner in the editor, "This harness repeats text PR Patrol now supplies", with **Remove**. Remove strips the match into the draft for you to save. Nothing is rewritten on disk without that click. Until then, the repeated text is merely duplicated in the prompt. The same check runs on pasted and imported harnesses.
- **SPEC.md §7.1–7.2:** a harness is the middle of the prompt, and PR Patrol supplies the opening, the closing line and the contract. The editor shows all three, read-only around the body.
- **Tests** (`HarnessTests.swift`, `StackReviewTests.swift`):
  - Prompt order.
  - Contract v4.
  - Templates no longer contain the header or footer.
  - Detection and removal of a repeated header or footer, including whitespace variants, the "as described below" variant, and a body that only mentions the phrase mid-text.

**Verify** by running the app:
- Open Review Harnesses and check the three-part layout and that the greyed parts reject typing.
- Open a pre-existing "Deep review" and use **Remove**.
- Preview shows the header and footer once.
- A headless review of the sandbox PR records contract v4 in its run.

## Sequencing

Owner request first, because it is small, independent and already decided. Then 1 → 2 → 4 → 3, with 5 deferred.
- #1 targets the stated pain and is mostly composed of existing parts.
- #2 makes every review, automatic or manual, more useful.
- #4 rides on #1's settle clock.
- #3 needs accumulated adjudication data, and its playbook is the first thing the future service will share.

## Considered, not chosen

- **CI-failure triage session.** Valuable, but CI wasn't named as a bottleneck.
- **Stack landing / merge-queue orchestration.** Same reason.
- **@copilot hand-off.** The team doesn't use Copilot's agent.
- **A standalone metrics dashboard.** Folded into #3 and #5.
- **Dedicated-user sandbox.** Promoted to a guardrail note under #1.

## Verification: how we'd know it worked

Take a baseline from `state.sqlite` events before shipping anything, then compare. All four are derivable from data PR Patrol already stores:
- Time from eligible to first review (#1).
- Share of approved PRs reviewed at their final head (#1, #2).
- Finding acceptance rate per category or rule (#3).
- Rounds per thread, and time from last push to approval (#4).

## On approval

1. Save this as `.plans/PRODUCT-PROPOSALS.md` on a new branch (never on `main`), committed locally and not pushed.
2. Save a feedback memory: for automation that writes to GitHub, the owner prefers acting by default (auto-post) with an opt-in manual gate. This reverses the old "held by default" principle.
3. Pick one proposal to plan in detail, with SPEC.md edits at outcome level. Team mode gets its own session.
