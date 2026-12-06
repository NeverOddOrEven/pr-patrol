# Agent CLI notes

What PR Patrol relies on in each CLI, and how sure of it we are (SPEC §0, §7.4). All of an
agent's flags live in its adapter under `Sources/PRPatrolCore/Agents/`.

Last checked 2026-12-04.

| Agent | Status |
|---|---|
| Claude Code | **Verified** against 2.1.337 on macOS, with real sessions |
| Cursor | **Unverified.** Built from `SPEC.md`; the CLI has been renamed (below) |
| Copilot | **Unverified.** Built from GitHub's documentation; not installed here |

Run `make verify-agents` on a machine that has the CLIs. It writes
`build/verify-agents-report.md` with each version, help text, model list, a trial session and a
denied-command test. The report holds raw CLI output, so check it before sharing it.

## Claude Code (verified)

| Use | Arguments |
|---|---|
| Interactive | `"<prompt>" --session-id <uuid> [--model m] [--effort e] --dangerously-skip-permissions --disallowedTools "Bash(cmd:*)" …` |
| Headless | the same, plus `-p --output-format stream-json --verbose` |
| Resume | `--resume <id>` in place of the prompt and session id |
| Version / login | `--version`, `auth status` (JSON with `loggedIn`) |

- `-p --output-format stream-json` fails without `--verbose`.
- The prompt must come before `--disallowedTools`, which takes every value after it.
- Efforts: `low`, `medium`, `high`, `xhigh`, `max`.
- There is no context flag. A `[1m]` suffix on the model name selects the 1M context
  ([model configuration](https://code.claude.com/docs/en/model-config)); `sonnet[1m]` was
  accepted. Newer models have it natively.
- Deny rules **do** hold with permissions bypassed, including inside compound commands
  (`echo start && curl --version`). They can be sidestepped by spelling a command another way
  (`git -C . push`) ([permissions](https://code.claude.com/docs/en/permissions)).
- Stream: `system`/`init` carries `session_id` and `model`; refusals appear as
  `system`/`permission_denied`; the `result` event carries `result`, `is_error`,
  `session_id` and `permission_denials`. An unknown model reports `subtype: success` with
  `is_error: true`, so `is_error` decides.
- **Interactive sessions in a folder Claude hasn't seen show a workspace trust question**,
  even with permissions bypassed, and the highlighted default is "No, exit". Each PR's
  worktree is a new folder the first time. PR Patrol doesn't answer it or edit Claude's
  settings.
- **Your user-level settings apply to review sessions**, including hooks and MCP servers, and
  MCP tools are usable with permissions bypassed. To leave MCP servers out, set
  `agents.claude.extraArgs: ["--strict-mcp-config"]` (listed in `--help`; its effect here
  hasn't been tested).
- Variables set by a surrounding Claude Code session (`CLAUDECODE`, `CLAUDE_CODE_*`) are
  removed from the agent's environment.

## Cursor (unverified)

**The Cursor CLI appears to have been replaced.** Cursor's CLI documentation now redirects to
`docs.grok.com`, and [its changelog](https://docs.grok.com/build/whats-new) describes a new
`grok` CLI ("if the version starts with `2.`, you're on the new CLI"), reached from the old one
by `cursor-agent update --channel grok` and reversed by `cursor-agent update --channel cursor`.
The old CLI's documentation could no longer be read.

PR Patrol therefore implements Cursor as `SPEC.md` describes it, and refuses a binary that
identifies itself as Grok Build, naming the rollback command. A Grok Build adapter would be a
separate piece of work; its [CLI reference](https://docs.grok.com/build/cli/reference.md)
differs (`--always-approve`, `--cwd`, `--allow`/`--deny`, `grok models`, TOML config).

Assumed, to confirm on the work machine:

| Use | Arguments |
|---|---|
| Interactive | `--force [--model slug] "<prompt>"` |
| Headless | `-p --output-format stream-json --workspace <wt> --trust --force [--model slug] "<prompt>"` |
| Resume | `--resume <id> --force [--model slug]` |
| Version / identity / login / models | `--version`, `about`, `status`, `--list-models` |

- Deny rules are written to the worktree's `.cursor/cli.json` as `Shell(cmd)`. Whether
  project-level permissions load in both modes is unconfirmed.
- Whether interactive mode needs `--force` is unconfirmed.
- Effort and context are encoded in model slugs: map them with `agents.cursor.modelSlugs`.
- The stream is read as the same `system`/`assistant`/`result` events as Claude's.
- Detection of an administrator disabling headless mode matches on wording that is a guess.

## Copilot (unverified)

From the [command reference](https://docs.github.com/en/copilot/reference/copilot-cli-reference/cli-command-reference):

| Use | Arguments |
|---|---|
| Interactive | `--allow-all-tools --deny-tool … [--model m] [--effort e] [--context c] --session-id <uuid> -i "<prompt>"` |
| Headless | the same options, then `-s --output-format json --no-ask-user -p "<prompt>"` |
| Resume | `--resume=<id>` plus the options |

- **`-i` is not in the options table** of the reference. `SPEC.md` relies on it; confirm it.
- Deny rules: `shell(gh:*)` for a single command, `shell(git push)` for a two-word one. Deny
  beats allow.
- Efforts: `low`, `medium`, `high`, `xhigh`, `max`. Contexts: `default`, `long_context`
  (documented for new interactive sessions; headless behaviour unconfirmed).
- The JSON Lines event schema is undocumented, so PR Patrol searches events for the session id,
  model and a `prpatrol-findings` block. The normal path is the `findings.json` file.
- No non-interactive login check or model list is documented.
- `--trust-folder` is deliberately not passed: it would trust a folder's hooks and MCP servers.
  Interactive sessions may ask about folder trust.
- Copilot also reads `GEMINI.md`, so review worktrees take that file from the base branch too.
- It prefers `COPILOT_GITHUB_TOKEN` for its own login; PR Patrol leaves that variable alone
  unless it holds PR Patrol's token. `GH_TOKEN` and `GITHUB_TOKEN` are removed.
