---
name: code-review-client
description: Check that Claude Code, Cursor, Copilot and Grok Build are current, audit PR Patrol's adapters against them, and recommend how to use each to its fullest.
disable-model-invocation: true
---

# Agent CLI audit

PR Patrol drives four agent CLIs and aims to use each to its fullest, not the least common denominator. A capability
worth having is configurable (a validated key under `agents.<kind>` and a Settings control), follows the conventions
the other agents follow, and keeps that CLI's own strengths. All four are held to the same bar.

Throughout:

- Report in chat only. Change no files or code.
- Never install, update or log in.
- Web requests, searches included, carry no project or personal details.

## 1. Check versions

Run `bash "${CLAUDE_SKILL_DIR}/check-versions.sh"` and show its table and notes.

## 2. Stop if anything isn't current

If any CLI is behind, unknown or not installed, show the update command and ask with AskUserQuestion: proceed as is,
or wait while the user installs.

| CLI | Update |
|---|---|
| Claude Code | `claude update` |
| Cursor | `cursor-agent update` |
| Copilot | `copilot update` |
| Grok Build | `grok update` |

- For a missing CLI, point to the vendor's install instructions instead.
- A copy of Grok Build installed through `cursor-agent update --channel grok` may be managed differently from
  `grok update`; say so.
- If `cursor-agent` has been switched to Grok Build, `cursor-agent update --channel cursor` switches it back.

If the user chooses to wait, ask them to say when they're done, then run the script again and repeat this step.

## 3. Audit the adapters

Launch four subagents in one message, one per CLI. Put all of this in each prompt, since they see none of this file:

- The CLI, its installed and latest versions, and the standard above.
- Read-only: no edits, installs, updates, logins or model requests. Web requests carry no project or personal details.
- Run only `--version`, `--help`, help topics and model lists, each with
  `DISABLE_AUTOUPDATER=1 COPILOT_AUTO_UPDATE=false GROK_DISABLE_AUTOUPDATER=1`. Give `cursor-agent` model lists its
  hidden `--disable-auto-update` flag too, or it can update itself in the background.
- Read its adapter and the shared files in `Sources/PRPatrolCore/Agents/`, its config keys in
  `Sources/PRPatrolCore/Config/`, its Settings UI in `Sources/PRPatrol/Views/`, its tests in `Tests/PRPatrolCoreTests/`
  and `docs/agent-cli-notes.md`.
- Compare them with the current vendor docs, the changelog since the version the notes last checked, and `--help`.
- Return broken or deprecated usage (flags, settings, environment variables, output formats the adapter parses) and new
  capabilities PR Patrol doesn't use. Give each its evidence (URL, changelog version, `--help` line, file and line) and
  mark it verified or unverified.
- For Cursor, also: has Cursor announced an end of support for `cursor-agent`?

A CLI that isn't installed is still audited from its docs.

## 4. Live checks only with permission

Ask before any real model request, and before running `make verify-agents` in either form. In full it runs up to eight
sessions (two for each installed CLI) with the user's configured model and permissions (by default, allow-all flags in
an empty temporary folder). `ARGS=--no-sessions` makes no model request.

Put the variables from step 3 in front of the command. None of them stops `cursor-agent` updating itself during it, so
say so when asking, and run step 1 again afterwards if Cursor was involved. The report,
`build/verify-agents-report.md`, holds raw CLI output that can include account details, so quote only what a finding
needs.

## 5. Report

In chat, in this order:

1. Versions: the table from step 1.
2. Capability matrix: each capability against the four CLIs (used, available but unused, not offered).
3. Defects: broken or deprecated usage, worst first, with file and line.
4. Recommendations, ranked. For each: its value, config key, Settings control, and where the other three CLIs stand.

Mark every unverified claim.
