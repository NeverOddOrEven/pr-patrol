# Agent CLI notes

What PR Patrol relies on in each CLI, and how sure of it we are (SPEC §0, §7.4). All of an
agent's flags live in its adapter under `Sources/PRPatrolCore/Agents/`.

Last checked 2026-12-06 (instruction loading, below); the rest 2026-12-04.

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

- `-i PROMPT` (start interactive and run the prompt) **is** in the command reference's options table (checked 2026-12-06); an earlier note here said it wasn't. Still untried.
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

## What each agent reads from a repository (checked 2026-12-06)

For the review briefing, and to settle what the sanitizer must remove. **Nothing here was tried
against a real session**: Claude Code's pages were read and `claude --help` checked, and the
other two come from documentation alone. The table in code is
`Sources/PRPatrolCore/Agents/AgentInstructionFiles.swift`; a test checks it against the sanitizer.

### Claude Code (documentation: [memory](https://code.claude.com/docs/en/memory), [settings](https://code.claude.com/docs/en/settings), [permissions](https://code.claude.com/docs/en/permissions), [plugins](https://code.claude.com/docs/en/plugins/components); none shows a date)

| What | Finding |
|---|---|
| Read at start | `CLAUDE.md`, `.claude/CLAUDE.md`, `CLAUDE.local.md` in the working directory **and every folder above it, up to the filesystem root**. `.claude/rules/**/*.md` without `paths:` |
| Read on demand | `CLAUDE.md` in a sub-folder, when a file there is read or edited; `.claude/rules/` files with `paths:` front matter, when a matching file is touched |
| `AGENTS.md` | Read only when no `CLAUDE.md` exists in the folder or above it (needs v2.1.277 or later); also `.claude/AGENTS.md` |
| Imports | `@path` in `CLAUDE.md` or `AGENTS.md`: relative to the importing file, absolute and `@~/` allowed, four levels deep, skipped inside code spans and blocks. A path outside the repository asks for approval; whether it asks under `-p` isn't documented |
| User level | `~/.claude/CLAUDE.md`, `~/.claude/rules/`, `~/.claude/settings.json`; on macOS `/Library/Application Support/ClaudeCode/CLAUDE.md` and `managed-settings.json` |
| Runs code from the repository | `.claude/settings.json` and `settings.local.json` (hooks, `env`, `apiKeyHelper`, plugins), `.mcp.json`, `.claude/skills`, `commands`, `agents`, `output-styles`, `workflows`. **`claude -p` loads `.mcp.json` servers without asking, and uses repository hooks and `env` in a folder it has never trusted** |

PR Patrol already removes all of those. Two notes on fidelity, both in the safe direction: a
worktree lives under `~/PRPatrol/worktrees/…`, so Claude Code also reads any `CLAUDE.md` in those
folders and above (PR Patrol writes none, and the briefing lists them as expected); and
`.claude/AGENTS.md` is read by Claude Code but removed with the rest of `.claude/`.

### Copilot CLI (documentation: [custom instructions](https://docs.github.com/en/copilot/how-tos/copilot-cli/add-custom-instructions), [command reference](https://docs.github.com/en/copilot/reference/copilot-cli-reference/cli-command-reference), [config directory](https://docs.github.com/en/copilot/reference/copilot-cli-reference/cli-config-dir-reference); **unverified**)

| What | Finding |
|---|---|
| Repository files | `AGENTS.md`, `CLAUDE.md`, `.claude/CLAUDE.md`, `GEMINI.md`, `.github/copilot-instructions.md`, `.github/instructions/**/*.instructions.md`, `.claude/rules/**/*.md`, all merged. Read from the working directory, the git root, and the folders between. Whether unscoped files load at start is not stated |
| Path-scoped | `.github/instructions/**/*.instructions.md` with `applyTo:`; `.claude/rules/` with `paths:` (`applyTo` also works). Applied when a matching file is read or edited |
| Imports | `@path` in `AGENTS.md`, `CLAUDE.md` and `copilot-instructions.md`; not in `GEMINI.md` or `*.instructions.md`. Relative to the file. The pages disagree on whether absolute paths work (one says they are refused) |
| User level | `~/.copilot/copilot-instructions.md`, `~/.copilot/instructions/**` (`$COPILOT_HOME` moves it); `COPILOT_CUSTOM_INSTRUCTIONS_DIRS` adds folders |
| Runs code from the repository | `.github/copilot/settings.json` and `settings.local.json`, `.github/hooks/*.json`, `.mcp.json`, `.github/mcp.json`, skills (`.github/`, `.agents/`, `.claude/`), `.github/agents` and `.claude/agents`, `.github/lsp.json`, and, per GitHub's blog, a root `lsp.json` |
| Not stated | How trust prompts behave under `-p` and `-i`; where the "git root" is inside a linked worktree; whether `.vscode/mcp.json` is read directly |
| `-i` | **Documented**: `-i PROMPT` / `--interactive=PROMPT` starts an interactive session and runs the prompt. This corrects the note above that it wasn't in the options table |

### Cursor, and what it became (**unverified**; both CLIs are documented only at docs.grok.com)

- Confirmed again: `cursor.com/docs/cli/*` and `cursor.com/docs/context/rules` answer with a 308
  to `docs.grok.com`, and the old CLI's own pages are not readable anywhere. The
  [changelog](https://docs.grok.com/build/whats-new) says the new `grok` CLI combines the Grok and
  Cursor CLIs, reached by `cursor-agent update --channel grok` and reversible with
  `cursor-agent update --channel cursor`.
- **The flags this app passes to `cursor-agent` are documented nowhere now.** Only third-party
  sources show them in use (`-p`, `--output-format stream-json`, `--workspace`, `--trust`,
  `--force`, `--model`). Nothing documents a positional initial prompt, `--list-models` or the
  project-level `.cursor/cli.json` with `Shell(cmd)` rules. The adapter stays as it is until you decide.
- Grok Build differs: `--cwd` for `--workspace`, `--always-approve` for `--force`,
  `--output-format streaming-json`, `grok models`, `--allow`/`--deny` rules (deny wins, and
  still applies with `--always-approve`), `-p/--single`, `grok inspect --json` to list what it found
  in a folder. Project permission rules live in `.grok/config.toml` or `.claude/settings.json`.
- Instruction files (Grok Build, from its project-rules page and user guide): `Agents.md`, `AGENTS.md`,
  `AGENT.md`, `Claude.md`, `CLAUDE.md`, `CLAUDE.local.md`, `.claude/CLAUDE.md`, and `*.md` directly
  inside `.grok/rules/`, `.claude/rules/` and `.cursor/rules/` (no sub-folders; `.mdc` and front matter
  are not applied). Read from the git root down to the working directory. No import syntax is
  documented. User level: `~/.grok/rules/`, `~/.claude/rules/`, `~/.cursor/rules/`.
- Loading anything from a repository (instructions, skills, hooks, project MCP and language
  servers, plugins) is gated by folder trust, granted by `--trust` or a stored grant in
  `~/.grok/trusted_folders.toml`; `GROK_FOLDER_TRUST=0` turns the gate off. Without trust, they are
  said to be skipped; this was not tested.

### The five paths left open by the last review

| Path | Decision |
|---|---|
| root `lsp.json` | **Removed** by the sanitizer. GitHub's blog says Copilot reads it; its reference docs name only `.github/lsp.json`, which was already removed. Elsewhere in a tree such a file is left alone |
| `.grok/` | **Removed** (config, hooks, skills, plugins), except `.grok/rules/*.md`, which come from the base like `.cursor/rules/`. The new Cursor CLI reads all of it. `.grok-plugin/` is removed too |
| `.github/plugin/`, `.plugin/` | Left alone. Copilot's reference describes them as manifest locations for plugins you install; it doesn't say a repository's own are loaded |
| `.cursor-plugin/` | Left alone. Not mentioned for any CLI |
| `.lsp.json` (root) | Left alone. Claude Code's pages call it a plugin file; only third-party blogs claim a project-level one. **Unconfirmed, so listed here** |

Also added: `AGENT.md` (read by Grok Build) is now taken from the base branch like `AGENTS.md`.
Not changed, listed here: `.github/allowed_models.txt` (Copilot's model allow-list) and
`.worktreeinclude` are not removed.
