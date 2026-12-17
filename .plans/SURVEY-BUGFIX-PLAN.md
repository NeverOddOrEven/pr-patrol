# Fixes for the bugs found while writing REVIEW.md

Half of a split plan: this half holds only what is still open. The fixes for bugs 1 to 11, with their decisions and tests, are implemented on main and are in `.plans/completed/SURVEY-BUGFIX-PLAN.md`.

## Context

A survey of the code for `REVIEW.md` turned up these bugs. They were then checked at c49817e with temporary tests
(since removed) and vendor help and docs. Nothing in the source was changed. Line numbers are as of that commit.

**Not pushed on purpose.** This repository is public, and several sections say how to exploit a bug that is not fixed
yet. Fix them before pushing `main`. `REVIEW.md` takes effect for local reviews only once it is pushed.

## Outcome (2026-12-15), open items only

The three live checks (Grok Build's rule forms for bug 12, Copilot's matching for bug 9, an empty `CLAUDE_CODE_EFFORT_LEVEL` for bug 10) are items 1 to 3 of `.plans/MANUAL-CHECKS.md`.

Bugs 9 and 10, named above, are fixed in code and in the completed half; what is open for them is the live check.

## Agent CLIs

Already on main for bug 12 (commit 2d0d20d): the bare `Bash(cmd)` allow rule is gone and only `Bash(cmd *)` is sent, and a test and the agent CLI notes record it. Not done: the live check below, with Grok Build signed in.

### 12. Grok Build's restricted-mode allow rules match too much

**Status:** from Grok Build 2.0.13's bundled docs, not run. Confirm with a live check before changing anything.

**Severity:** high if confirmed. In restricted mode the agent reads content from a hostile pull request, and an allow
rule meant for a read-only command would let it run others.

**Cause.** `GrokAdapter.swift:75` includes a bare `Bash(cmd)` allow rule. The docs describe that form as a prefix with
no word boundary ("`Bash(git)` matches `gitleaks`"). So `ls` would allow `lsof`, and `git diff` would allow
`git difftool -x ...`, which runs any command.

**Fix.** Use a form that matches only the command and the command followed by a space. A live check has to show which
rule forms do that. Keep this consistent with the deny forms in bug 9.

**Tests:** the arguments Grok is launched with carry no prefix-only allow rule.

**SPEC/docs:** record the rule forms and the check in the agent CLI notes, with version and date.
