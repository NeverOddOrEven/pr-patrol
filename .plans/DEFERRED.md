# Deferred: ideas scoped out on purpose

These are ideas that earlier plans left out on purpose, collected from the "Not in this round", "Not in this plan" and "Out of scope" sections of the completed plans. They are not committed work: nothing here has a plan, an owner or a date, and none of it is open work in the sense of `.plans/`. Each was checked against `Sources/`, `Tests/` and SPEC section 15 on 2026-12-17 and is not built. If one is wanted, it needs a plan of its own. The last section, "Found in review, 2026-12-17, not in any plan", is different: it lists gaps no plan ever listed, not ideas scoped out.

Each item is in its original words, cut from the completed plan it came from (the plans keep a line pointing here). "SPEC 15" says whether SPEC section 15 ("Not built", which opens "Nor planned, except where §16 plans part of it") lists it. SPEC section 16 plans only House Standards, so no item here is covered by it.

Not collected here, because they are not ideas that were scoped out: items that were built later (they stay in the completed plans), and "house standards (3)" and "team mode (5)", which the Queue Autopilot, Change Brief and Closed-loop plans name and which are tracked in `.plans/HOUSE-STANDARDS-PLAN.md` and `.plans/PRODUCT-PROPOSALS.md`.

Eighteen items, in seven groups: Fix sessions 1, Stacked reviews 3, Queue Autopilot 4, Change Brief 4, Closed-loop 3, Render check 2, Initial improvements 1. Fourteen are listed in SPEC 15 as not planned (two of them, 5 and 13, for half of their wording); four are not.

## FIX-SESSIONS-PLAN (1 item)

Source: `.plans/completed/FIX-SESSIONS-PLAN.md`, "Not in this round".

1. > An editable fix prompt (it is app-owned, like the contract).

   SPEC 15: listed as not planned ("an editable prompt for one", where "one" is a session on the branch).

## STACKED-REVIEWS-PLAN (3 items)

Source: `.plans/completed/STACKED-REVIEWS-PLAN.md`, "Not in this round".

2. > A whole-stack run that posts to several pull requests.

   SPEC 15: listed as not planned ("a review of a whole stack as one change that places each finding in the pull request it belongs to"). Review Stack, which runs one session with a run for each member and posts each to its own pull request, was built later and is not this.

3. > Replying on a lower pull request's threads from a review of a higher one.

   SPEC 15: listed as not planned (the same entry as the item above).

4. > Re-reviewing automatically when a fix is lost (automatic review isn't built at all).

   SPEC 15: not listed. The parenthesis is out of date: automatic review was built later by Queue Autopilot. A lost fix still only raises the `stackFixLost` event and offers Re-check; autopilot does not act on it.

## QUEUE-AUTOPILOT-PLAN (4 items)

Source: `.plans/completed/QUEUE-AUTOPILOT-PLAN.md`, "Not in this round".

5. > Full automatic re-review of new code after a push (owner chose re-check only), and passing the inter-diff (proposal 4).

   SPEC 15: the first half is listed as not planned ("an automatic full review of new code pushed after a review"). The second half, passing the inter-diff, was built later by Phase 7 of `.plans/completed/CLOSED-LOOP-PLAN.md` (`InterDiff`); only the first half is deferred.

6. > Polling while locked.

   SPEC 15: listed as not planned ("autopilot while the screen is locked"). SPEC section 5 says polling never happens while the screen is locked.

7. > Autopilot on the user's own pull requests.

   SPEC 15: listed as not planned.

8. > Running sessions as a dedicated macOS user.

   SPEC 15: listed as not planned ("running sessions under a dedicated macOS user, so a compromised session can't read the user's credentials").

## CHANGE-BRIEF-PLAN (4 items)

Source: `.plans/completed/CHANGE-BRIEF-PLAN.md`, "Not in this round".

9. > Split into Stack for a pull request with others stacked on it, or whose head is in a fork.

   SPEC 15: listed as not planned. `SplitSession` refuses both cases with a reason.

10. > Creating split pull requests on someone else's behalf. Their agent does it from the comment.

    SPEC 15: listed as not planned ("creating split pull requests on someone else's behalf").

11. > A brief-only run without a review, and a full diff viewer in the app.

    SPEC 15: listed as not planned ("a brief without a review, a full diff viewer").

12. > Posting the change map, the unclaimed changes or verify-yourself to GitHub.

    SPEC 15: listed as not planned ("posting the change map, unclaimed changes or verify-yourself").

## CLOSED-LOOP-PLAN (3 items)

Source: `.plans/completed/CLOSED-LOOP-PLAN.md`, "Not in this round".

13. > A hand-off that wakes a CI agent (Claude Code Action or another); a local fix by PR Patrol on someone else's branch.

    SPEC 15: the first half is listed as not planned ("posting the 'For your agent' brief to a comment-triggered agent in a repository's CI"). The second half is not listed. It means a fix PR Patrol makes on its own; the Fix Feedback and Open Session sessions the user opens, which can push to a pull request's branch, are a different feature and were built.

14. > Answering replies on threads PR Patrol didn't start, or on the user's own pull requests.

    SPEC 15: listed as not planned ("answering replies on threads PR Patrol didn't start or on the user's own pull requests").

15. > Answering review-body feedback after a fix session.

    SPEC 15: listed as not planned ("answering feedback in a review's body after a fix session").

## RENDER-CHECK-PLAN (2 items)

Source: `.plans/completed/RENDER-CHECK-PLAN.md`, "Not in this plan".

16. > Redirects from an allowed domain.

    SPEC 15: not listed. SPEC section 12 records it as a known limit: "An allowed image domain is trusted not to redirect elsewhere."

17. > Mentions, which GitHub links in a later step the parser doesn't have.

    SPEC 15: not listed. SPEC section 12 records that an @-mention in an unattended post notifies whoever it names unless `review.allowMentions` is off.

## INITIAL-IMPROVEMENTS-PLAN (1 item)

Source: `.plans/completed/INITIAL-IMPROVEMENTS-PLAN.md`, "Out of scope" (the first of the clauses in its single sentence; the other clauses were built later or were limits of that round, and stay there).

18. > Cost/token/turn tracking and duration analytics

    SPEC 15: not listed under this name; the nearest entry is "harness comparison and metrics". Nothing in `Sources/PRPatrolCore` records tokens, turns or cost.

## Found in review, 2026-12-17, not in any plan (2 items)

Two gaps found by the targeted review of Queue Autopilot's Phase 6 and Closed-loop's Phase 7 interfaces. Neither is in a "Not in this round" section of any plan or in SPEC section 15, so they are not scoped-out ideas like the items above; they were never listed. Both were confirmed in the code on `main` at `32dea40`. The text below is written from the code, not cut from a plan.

A. **A pull request row shows only its first reason.** `Sources/PRPatrol/Views/PRListView.swift:325` shows `attention.headline`, which is `reasons.first?.title` (`Sources/PRPatrolCore/Sync/Attention.swift:109`); the only other use of `attention.reasons` in `Sources/PRPatrol` is the "seen" test at `PRListView.swift:334`. The reasons are appended in a fixed order (`Attention.swift:125-167`): autopilot posted, ready to post or findings waiting, failed or interrupted, then answers ready to post (135), autopilot answered (138), Talk to the author (142), and last the update and not-reviewed reasons. So a pull request with findings waiting and answers waiting shows only "Findings waiting", and "N answers ready to post" and "Talk to the author" (Closed-loop's) show in the row only when none of the reasons before them applies. The reasons after them, "Updated since your review" with its re-check count (Queue Autopilot's) among them, are hidden by any of the reasons before. It affects what the owner can see without opening the pull request.

B. **The Your Move help popover lists none of the new reasons.** `Sources/PRPatrol/Views/MainView.swift:93-102` lists eight reasons (Findings waiting, Review failed, Replies to answer, Not reviewed yet, Updated since your review, Changes requested, Approved, New feedback). Absent are Queue Autopilot's "Autopilot posted", "ready to post" and the re-check count on "Updated since your review", and Closed-loop's "answers ready to post", "Autopilot answered" and "Talk to the author". "Review interrupted" and "The fix in #N may be gone", which other rounds added, are absent too. It affects the one place the app explains why a pull request is in Your Move; SPEC section 11's description of the rows does name them.
