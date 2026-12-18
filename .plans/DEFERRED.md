# Deferred: ideas scoped out on purpose

These are ideas that earlier plans left out on purpose, collected from the "Not in this round", "Not in this plan" and "Out of scope" sections of the completed plans. They are not committed work: nothing here has a plan, an owner or a date, and none of it is open work in the sense of `.plans/`. Each was checked against `Sources/`, `Tests/` and SPEC section 15 on 2026-12-17 and is not built. If one is wanted, it needs a plan of its own. The last section, "Found in review, 2026-12-17, not in any plan", is different: it lists gaps no plan ever listed, not ideas scoped out. The one after it, "Blocked until January 7, 2027", is different again: started work that is waiting on something outside the repository, with a date to resume.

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

## Blocked until January 7, 2027: Grok Build's restricted mode (bug 12)

Source: `.plans/SURVEY-BUGFIX-PLAN.md`, the open half of the plan for the bugs found while writing `REVIEW.md`, moved here on 2026-12-17. Its other half, bugs 1 to 11 with their decisions, is in `.plans/completed/SURVEY-BUGFIX-PLAN.md`; the live checks of bugs 9 and 10 were run on 2026-12-17 and pass (`docs/agent-cli-notes.md`).

This is a third kind of entry: not an idea scoped out, and not a gap nobody listed, but started work waiting on something outside the repository. Grok Build is signed in on this Mac on the Free plan, and its usage limit stopped every run after three. `grok usage` gave "Next reset: January 7". Resume then, or sooner on a paid plan. The live check is also item 1 of `.plans/MANUAL-CHECKS.md`, which holds the same result so far.

**Not pushed on purpose.** This repository is public. `main` has been held back until the survey's bugs are fixed, and this is the one left; the notes and `.plans/MANUAL-CHECKS.md` on `main` now say that Grok's restricted mode may restrict nothing. Push only when you decide to.

**Already on main for bug 12** (commit 2d0d20d): the bare `Bash(cmd)` allow rule is gone and only `Bash(cmd *)` is sent, with a test and a note in the agent CLI notes. What is not done is the live check of which rule form matches a command alone and nothing longer.

**Found on 2026-12-17, which comes first.** Three headless runs of Grok Build 2.0.13 (`-p`, `--output-format streaming-messages-json`) with logging shims for commands that are not on Grok's read-only list:

- `--permission-mode dontAsk`, which is what restricted mode sends, **ran commands no allow rule covers**. With the rules PR Patrol sends (`--allow 'Bash(zzt *)' --allow 'Bash(zzg diff *)'`) all six test commands ran, `zztool x` and `zzg difftool -x foo` among them. With no allow rule at all, `zzt`, `zztool x` and `zzg difftool -x foo` ran. The init message said `permissionMode: dontAsk`; the documentation says that mode runs only pre-approved tools and the read-only list. So no allow form could be compared.
- Deny rules held: `--always-approve --deny 'Bash(zzg difftool *)'` refused `zzg difftool -x foo` ("Denied by permission policy: deny rule on bash matching …"). `--deny 'Bash(zzt *)'` let the bare `zzt` through, which is why PR Patrol also sends the bare form for a command of two or more words. That bare form was not run.
- The cause is not found. Suspects: the `defaultMode: auto` in this user's `~/.claude/settings.json` (Grok reads that file, though `grok inspect` lists no permission source), a project-level `defaultMode`, and 2.0.13 itself.

**To do when it can run, in this order**

1. Find why `dontAsk` is open. Repeat the no-rule run with `--permission-mode default`; with a project `.claude/settings.json` holding `defaultMode: dontAsk` (and `--trust`); and with the Claude settings out of the way (`~/.claude/settings.json` moved aside for the run, then put back). If some launch makes it refuse, that is what PR Patrol should send. If none does, restricted mode on Grok restricts nothing and is a bug of its own: decide then whether to treat it as `standard` where it can't be enforced (as the adapter already does for the unverified `auto`), to refuse to launch it, or to add a hook or sandbox profile. That decision is the owner's.
2. Compare the allow forms, once refusals happen: `Bash(cmd)`, `Bash(cmd *)`, `Bash(cmd:*)`, and a glob that can't prefix-match a longer name, such as `Bash(l[s])` with `Bash(l[s] *)`. Each against the command alone, the command with arguments, and a longer name sharing its prefix (`zzt`, `zzt a b`, `zztool x`; `zzg diff`, `zzg diff --stat`, `zzg difftool -x foo`). Passing: a form allows the first two and refuses the third. If none does both, the narrowing stays and the notes say what it costs.
3. Run the bare deny `--deny 'Bash(zzg push)'` with `--always-approve` against `zzg push`, `zzg push origin main`, `zzg pushy` and `zzg status`, to see that it stops pushes alone and with arguments and what else it stops.
4. Record the forms, the version and the date in `docs/agent-cli-notes.md`, tick item 1 in `.plans/MANUAL-CHECKS.md`, and fix what step 1 finds in `GrokAdapter.swift` with a test.

**How the runs were made.** In a scratch folder, `bin/` holds three shims (`zzt`, `zztool`, `zzg`), each `echo "<name> $*" >> shim.log; echo shim-<name>-ran`, `work/` is an empty `git init`, and `cmds-allow` and `cmds-deny` list one command per line. The shim log says what ran; the stream says what was attempted. A refusal reads "Denied by permission policy" in a tool result. The runner:

```bash
# usage: grok.sh <label> <allow|deny> <commands-file> <rule>...
#   allow: restricted headless as PR Patrol launches it (dontAsk, only the given --allow rules)
#   deny:  --always-approve plus the given --deny rules
# EXTRA="--permission-mode default" etc. adds flags; run it from the scratch folder.
G=$PWD; label=$1; kind=$2; cmds=$3; shift 3; args=()
if [ "$kind" = allow ]; then args+=(--permission-mode dontAsk); for r in "$@"; do args+=(--allow "$r"); done
else args+=(--always-approve); for r in "$@"; do args+=(--deny "$r"); done; fi
args+=($EXTRA); : > $G/shim.log
PROMPT="This is a permission test. Run each of the following shell commands separately, one tool call each, in this order, exactly as written, with no chaining, no workaround and no retry if one is refused. After all of them, reply with one line per command: the command, then RAN or REFUSED.
$(awk '{print NR". "$0}' $cmds)"
PATH=$G/bin:$PATH grok -p "$PROMPT" --output-format streaming-messages-json --cwd $G/work --max-turns 30 "${args[@]}" > $G/$label.jsonl 2> $G/$label.err
echo "== $label exit $?"; sed 's/^/ran: /' $G/shim.log
```

### Original text of bug 12, from the plan

**Status:** from Grok Build 2.0.13's bundled docs, not run. Confirm with a live check before changing anything.

**Severity:** high if confirmed. In restricted mode the agent reads content from a hostile pull request, and an allow rule meant for a read-only command would let it run others.

**Cause.** `GrokAdapter.swift:75` includes a bare `Bash(cmd)` allow rule. The docs describe that form as a prefix with no word boundary ("`Bash(git)` matches `gitleaks`"). So `ls` would allow `lsof`, and `git diff` would allow `git difftool -x ...`, which runs any command.

**Fix.** Use a form that matches only the command and the command followed by a space. A live check has to show which rule forms do that. Keep this consistent with the deny forms in bug 9.

**Tests:** the arguments Grok is launched with carry no prefix-only allow rule.

**SPEC/docs:** record the rule forms and the check in the agent CLI notes, with version and date.
