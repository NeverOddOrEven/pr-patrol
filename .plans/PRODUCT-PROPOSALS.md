# PR Patrol: five proposals for the AI-era pull request

Half of a split plan: this half holds the proposals that are not built: 3 (House Standards, planned in `.plans/HOUSE-STANDARDS-PLAN.md`, not started) and 5 (Team mode, deferred), and the verification. Proposals 1, 2 and 4, the owner's request about a harness's opening and closing, the sequencing and the choices considered and not made are built, and are in `.plans/completed/PRODUCT-PROPOSALS.md`.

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

### 5. Team mode: DEFERRED to its own planning session
*Scope expansion: the owner plans to share soon, and per-instance features break once several instances watch the same repositories.*
- **Direction (owner, 2026-12-08).** A **PR Patrol backing service**, not the repository used as a database. It is a different scope and gets a separate, more rigorous planning session.
- **To be shared through it:** harnesses, house standards (#3), watched repositories and autopilot rules, and a team queue view.
- **Open decisions for that session:**
  - Who runs automatic reviews: a shared runner, claim-then-review, or assigned reviewer only.
  - Whose identity automatic comments post under: a bot or GitHub App, the runner's account, or a split between the two.
  - Whether a "reviewed at this head" status goes on GitHub, and whether it is required, informational, or not posted at all.
- **Constraint on #1–#4 meanwhile:** keep their new state (autopilot rules, Ready to Post queue, house standards, reply drafts) in self-contained, serialisable records, so it can move to the service later without reshaping.

## Verification: how we'd know it worked

Take a baseline from `state.sqlite` events before shipping anything, then compare. All four are derivable from data PR Patrol already stores:
- Time from eligible to first review (#1).
- Share of approved PRs reviewed at their final head (#1, #2).
- Finding acceptance rate per category or rule (#3).
- Rounds per thread, and time from last push to approval (#4).

