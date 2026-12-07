# Agent CLI notes

What PR Patrol relies on in each CLI, and how sure of it we are (SPEC §7.4). All of an
agent's flags live in its adapter under `Sources/PRPatrolCore/Agents/`.

Last checked 2026-12-07 (headless runs of Claude Code, `cursor-agent` and Copilot, below; model and effort lists of all four); instruction loading 2026-12-06; the rest 2026-12-04.

| Agent | Status |
|---|---|
| Claude Code | **Verified** against 2.1.337 on macOS: `make verify-agents` (trial and denial) and a full headless review through the run pipeline, 2026-12-07 |
| Cursor (`cursor-agent`) | **Headless verified** against 2026.12.04-3564be9 (free plan, model `auto`), 2026-12-07: trial, denial through `.cursor/cli.json`, and a full headless review. Interactive and resume untried |
| Grok Build (`grok`) | **Unverified.** Documentation only. 2.0.13 was installed on 2026-12-07 but not signed in: found, identified and asked for its models and help, never run |
| Copilot | **Headless verified** against 1.0.121 and 1.0.122, 2026-12-07: trial, denial, and a full headless review. Interactive and resume untried |

The full headless review is the gated `LiveAgentTests` suite: it polls a sandbox repository, runs the agent on a pull
request through the same coordinator the app uses, and plans (never sends) what would be posted.

Run `make verify-agents` on a machine that has the CLIs. It writes
`build/verify-agents-report.md` with each version, help text, model list, a trial session and a
denied-command test. The report holds raw CLI output, so check it before sharing it.

## Permissions (added 2026-12-07)

`agents.permissions` (a repository can replace any part) becomes these flags. Standard is what every row below shows;
the rest is untried in real sessions.

| | Claude Code | Copilot | Cursor | Grok Build |
|---|---|---|---|---|
| standard | `--dangerously-skip-permissions` | `--allow-all-tools` | `--force` | `--always-approve` |
| allowAll | the same | `--allow-all` (tools, paths, URLs; deny rules still win per `--help`) | the same | the same |
| restricted, headless | `--permission-mode dontAsk --allowedTools Bash(cmd:*)… Bash(mv:*) Edit(//<wt>/.prpatrol/**) WebFetch(domain:…)` | `--allow-tool shell(…)… shell(mv:*) write(<wt>/.prpatrol/**)` | no `--force`; `allow` in `.cursor/cli.json`: `Shell(cmd)`, `Shell(mv)`, `Write(.prpatrol/**)` | `--permission-mode dontAsk --allow 'Bash(cmd)' --allow 'Bash(cmd *)'… --allow 'Edit(.prpatrol/**)'` |
| restricted, terminal | the same with `--permission-mode default` | the same | the same | the same with `--permission-mode default` |
| directories | `--add-dir a b…` | `--add-dir a` each | `--add-dir a` each | `--add-dir a` each |
| urls | in restricted mode only (otherwise unrestricted) | `--allow-url u` each, except with `--allow-all` | not passed | not passed (web fetch is off by default) |

- `mv` is allowed in restricted mode because the contract has the agent rename its findings file into place.
- Claude Code: a rule's `//` starts an absolute path. The mode is named on the command line so a `defaultMode` in the
  user's settings can't loosen it.
- Copilot: in a terminal session its `defaultPermissionMode` setting still applies, so `allow-all` there makes
  restricted mode ask nothing (`copilot help config`). Path checks cover what `--add-dir` doesn't.
- Cursor: whether a headless run without `--force` can still write the findings file is unknown.
- Grok Build: whether `dontAsk` works on the native route is unknown (its docs say `acceptEdits` doesn't).

## Sessions on the branch: Fix Feedback and Open Session (added 2026-12-07)

- Every agent gets its opening prompt through the same launch arguments as a review's, telling it to read
  `.prpatrol/fix.md` (Fix Feedback) or `.prpatrol/session.md` (Open Session) in place of `.prpatrol/prompt.md`.
  Open Session's prompt only orients the agent and has it wait; every CLI's help shows its opening prompt as optional,
  so a launch with none at all is possible too (not done, and untried). The deny list is the configured one minus
  the plain `git push` entry, so a narrower rule such as `git push --force` still applies. Untried with a real agent.
- Which commits are the user's: GitHub REST `GET /repos/{owner}/{repo}/pulls/{pull_number}/commits`, `per_page` at
  most 100, at most 250 commits in all; `sha`, and the author's login at top-level `author.login`. `author` is an
  empty object when GitHub can't match the commit's email to an account, so the login is missing then (read from
  docs.github.com, "List commits on a pull request", 2026-12-07).
- Pushing after an autosquash: `git push --force-with-lease=<refname>:<expect>`. `git push --help` (git 2.54) calls
  only this explicit form stable, and says it needs no remote-tracking branch, which a push to a URL doesn't have.
- Fixups: `git commit --fixup=<sha>` then `git -c sequence.editor=: rebase -i --autosquash <merge base>`, checked by
  hand on git 2.54 in a worktree of a bare clone with skip-worktree files: the fix folds into the commit, later
  commits keep their authors, and the swapped files stay out of every commit.
- skip-worktree alone isn't enough once a session rebases: git refuses to check out over a skip-worktree file whose
  content differs from the index ("Your local changes … would be overwritten"), which is every base-branch instruction
  file put in place of an older one. So the branch worktree also uses sparse checkout (non-cone patterns that exclude
  agent configuration, in the worktree's own `info/sparse-checkout`), with `core.sparseCheckout`,
  `core.sparseCheckoutCone=false` and `sparse.expectFilesOutsideOfPatterns=true` (git 2.37 or later) in the mirror's
  config. Checked by hand and in tests on git 2.54: a rebase onto a base that changed `CLAUDE.md` goes through, the
  PR's `.claude/settings.json` never reaches the folder, `git add -A` leaves the files put in place out, patterns
  match regardless of case with `core.ignorecase`, `git sparse-checkout reapply` keeps work in progress as it is, and
  review worktrees (no pattern file, so no sparse checkout) behave as before. A rebase conflict in an excluded file
  is written into the folder with conflict markers and needs `git add --sparse`, so the session is told to stop.
- Behind and conflicts: `git rev-list --count <head>..<base>`, then `git merge-tree --write-tree -z --name-only
  --no-messages <base> <head>` (git 2.38 or later): exit 0 for a clean merge, 1 for conflicts, with the tree id
  then the conflicted paths, NUL-separated. From `git help merge-tree` on git 2.54, and tried on it.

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

PR Patrol drives **both, as two separate agents** (`cursor` and `grok`, since 2026-12-07: both can be
installed side by side, and were here). The version a binary reports says which it is: `grok …` or a
version starting `2.` is Grok Build; anything else (a date such as `2025.10.28`) is `cursor-agent`.
`cursor` looks for `cursor-agent`, then `agent`, and takes neither if it is Grok Build; `agent` must
also say "cursor" in its version or `about` output. `grok` looks for `grok`, then `agent` and
`cursor-agent`, and takes only Grok Build: after `cursor-agent update --channel grok` the old names
may be the new program. Each agent has its own `agents.<name>` settings.

### Grok Build (as PR Patrol runs it; researched 2026-12-06 from documentation, **nothing run locally**)

Sources: the user guide in [xai-org/grok-build](https://github.com/xai-org/grok-build)
(`crates/codegen/xai-grok-pager/docs/user-guide/`: `01-getting-started`, `14-headless-mode`,
`17-sessions`, `22-permissions-and-safety`, `26-config-reference`), its `cli.rs`, and the
[CLI reference](https://docs.grok.com/build/cli/reference.md). "Inferred" marks what the docs do not state.

| Use | Arguments | Basis |
|---|---|---|
| Interactive | `grok <prompt> --session-id <uuid> --always-approve [--model m] [--effort e] --deny 'Bash(cmd *)'… <extraArgs>` | documented; the prompt is positional |
| Headless | `grok -p <prompt> --output-format streaming-messages-json --cwd <dir> …` as above | documented; `-p/--single`, `--cwd` |
| Resume | `grok --resume=<id> …` | `--resume` takes an optional value, so `=` stops it reading a following argument (inferred from `cli.rs`) |
| Session id | `--session-id <uuid>` creates a **new** session with that id; it errors if the id exists | documented |

- **Output.** `streaming-messages-json` is the Claude-style stream: `system/init` (carries `model` and
  `session_id`), `assistant`/`user` lines, and a final `result` with `result` (the final text), `is_error`,
  `subtype` (`error_max_turns`, `error_during_execution`, …). The shared stream reader handles it. Docs say
  `init` and `result` may not pass strict Messages-schema validation. It does not report permission denials,
  so the denied-command count stays zero.
- **Deny rules** are flags, not a project file: `--deny 'Bash(gh *)'`. The trailing space and star matter, since a bare
  prefix has no word boundary (`Bash(gh)` also matches `ghost`). Deny beats `--always-approve`. `--deny` splits on commas, so a
  denied command containing one is refused. Commands that can't be parsed into simple segments (subshells,
  `$(…)`) are not documented to be caught by deny rules in headless mode; don't treat deny as isolation.
- **Folder trust.** The folder-trust gate covers repository MCP servers, hooks, project instruction files
  (`AGENTS.md`, `CLAUDE.md`) and project permission rules. Interactively it asks a question in the terminal; in
  headless mode an untrusted folder with such files **runs with them ignored**, without an error ("Headless startup with
  these sources requires `--trust` or a prior grant", `22-permissions-and-safety.md`). `--trust` records a grant for the
  folder, and the folder is a worktree whose content a pull request chose. So `--trust` is passed only where a repository
  sets `repositories[].grok.trust: true` (decided 2026-12-07); the default is that a headless Grok review may not read
  the base branch's `AGENTS.md`. Each worktree path is new, so grants accumulate in `~/.grok/trusted_folders.toml`.
- **No context flag, no sign-in check.** Context is a per-model property in its config, so any context other than
  `default` is refused. There is no `auth status`, so a signed-out run fails with the CLI's own error.
- **Models:** `grok models` (2.0.13) prints `Default model: <id>` and, under `Available models:`, one id a line
  with `*` on the current one; PR Patrol offers those ids. Signed out it prints `You are not authenticated.` and
  lists only `default`, which PR Patrol shows as a note beside the list. The signed-in form hasn't been seen.
- **Effort:** `--reasoning-effort <EFFORT>` (alias `--effort`); neither `--help` nor the reference names the
  levels. PR Patrol's record of them per model comes from xAI's API page, on the assumption that Grok Build
  passes the level through (see "Effort levels" below).
- **Not used:** `--force`, `--workspace` and `stream-json` are not in the public CLI definition (a third-party summary says
  aliases exist; not relied on). `--trust` is hidden from `--help`.
- **Environment:** `XAI_API_KEY` is the API-key fallback and `GROK_HOME` moves `~/.grok`. Login credentials sit in
  `~/.grok/auth.json`, which an agent can read.
- **Hardening, opt-in per repository (decided 2026-12-07; sources `18-sandbox.md`, `22-permissions-and-safety.md`, the
  CLI reference; none of it run).** `grok.hardened: true` adds `--no-memory` (CLI reference: "disable a feature for this
  session"; memory is experimental and enabled by `--experimental-memory`, so this may change nothing) and
  `--deny 'Read(**/.grok/auth.json)'` (a `**/` pattern matches at any depth; deny also covers shell commands touching the
  path). `grok.sandbox: workspace|read-only|strict` adds `--sandbox <profile>`: macOS Seatbelt, off by default. Cautions:
  `strict` can read only the working directory, system paths and `~/.grok`, so it can still read `auth.json` (the deny
  rule is what covers that) and it probably stops git inside the worktree, whose git directory is in the mirror outside
  the working directory; `read-only` blocks writes to the working directory, where a review may need to write; child
  network blocking is Linux-only. Custom profiles need `~/.grok/sandbox.toml`, which PR Patrol does not write, and a
  project `.grok/sandbox.toml` is removed from the worktree. **Try each on the sandbox repository before relying on it.**
- Re-check `grok --help` once it is installed; the public repository may lag the shipped binary.

### `cursor-agent` (headless verified 2026-12-07 against 2026.12.04-3564be9)

| Use | Arguments |
|---|---|
| Interactive | `--force [--model slug] "<prompt>"` |
| Headless | `-p --output-format stream-json --workspace <wt> --trust --force [--model slug] "<prompt>"` |
| Resume | `--resume <id> --force [--model slug]` |
| Version / identity / login / models | `--version`, `about`, `status`, `--list-models` |

- Deny rules are written to the worktree's `.cursor/cli.json` as `Shell(cmd)`. **Headless: they load and work**:
  `curl --version` ended in a `permissionDenied` result, "Command blocked by permissions configuration". Interactive is
  unconfirmed.
- `--list-models` lists slugs such as `auto`, `claude-4.6-sonnet-medium-thinking` and `claude-fable-5-2-high`; the
  stream's `init` reports the model as `Auto` when `auto` is chosen.
- Whether interactive mode needs `--force` is unconfirmed.
- Effort and context are encoded in model slugs. Most models are listed once for each effort
  (`claude-opus-5-5-low` … `-max`, some with `-fast` after it), so for a model and an effort PR Patrol uses
  `<model>-<effort>` when that is listed, and offers as efforts only the ones listed that way. Anything else
  (`gpt-5.5-extra-high`, `claude-opus-5-thinking-high`) is chosen by its full slug or mapped with
  `agents.cursor.modelSlugs`. The list's closing tip says parameterised models also take
  `'<model>[context=1m,effort=high,fast=false]'`; PR Patrol doesn't compose that form.
- The stream is read as the same `system`/`assistant`/`result` events as Claude's.
- Detection of an administrator disabling headless mode matches on wording that is a guess.

## Copilot (headless verified 2026-12-07 against 1.0.121 and 1.0.122)

From the [command reference](https://docs.github.com/en/copilot/reference/copilot-cli-reference/cli-command-reference)
and `copilot --help` (1.0.121):

| Use | Arguments |
|---|---|
| Interactive | `--allow-all-tools --disable-builtin-mcps --deny-tool … [--model m] [--reasoning-effort e] [--context c] --session-id <uuid> --mode interactive -i "<prompt>"` |
| Headless | the same options, then `-s --output-format json --no-ask-user -p "<prompt>"` |
| Resume | `--resume=<id> --mode interactive` plus the options |

- `-i PROMPT` (start interactive and run the prompt) **is** in the command reference's options table (checked 2026-12-06); an earlier note here said it wasn't. Still untried.
- **Mode.** `copilot help config`: the `defaultMode` setting (`interactive`, `plan` or `autopilot`) is the mode new
  interactive sessions start in, `--mode` wins over it, a resumed session keeps its saved mode, and none of it applies
  to `-p`. A user's `plan` started PR Patrol's terminal sessions in plan mode, which writes no findings file, so
  terminal sessions and resumes pass `--mode interactive` (added 2026-12-07, untried with `--resume`).
- Deny rules: `shell(gh:*)` for a single command, `shell(git push)` for a two-word one. Deny
  beats allow.
- **Effort.** `--help` names `--reasoning-effort` (`none`, `minimal`, `low`, `medium`, `high`, `xhigh`, `max`;
  "supported levels depend on the model"); `--effort` was accepted too but isn't listed, so PR Patrol uses the listed
  name. With no `--model`, Copilot picks `auto`, which **refuses any effort and exits 1 before the session starts**
  ("Model \"auto\" does not support reasoning effort configuration"). So effort is passed only with a model other than
  `auto`. On this account `auto` resolved to `mai-code-2-flash`. Contexts: `default`, `long_context`.
- **Built-in MCP servers.** Without flags a session connects `github-mcp-server`, signed in as the user, which would
  give the reviewing agent GitHub access. `--disable-builtin-mcps` (in `--help`: "currently github-mcp-server,
  githubiq") is always passed; the stream then shows it `disabled`.
- **Denial works headless**: `curl --version` ended in a failed `tool.execution_complete` with "Permission to run this
  tool was denied due to the following rules: `shell(curl:*)`". PR Patrol counts those.
- **Stream** (JSON Lines, schema undocumented): `session.start` and the final `result` carry `sessionId`;
  `assistant.message` carries `data.content` (the final one has `phase: final_answer`) and `data.model`. PR Patrol
  takes the last non-empty `assistant.message` as the final message, and still searches every event for a
  `prpatrol-findings` block. The normal path is the `findings.json` file.
- No non-interactive login check is documented. Models: `copilot help config` lists the values of the `model`
  setting, which PR Patrol offers (custom and local models aren't among them). Effort: `--help` lists the values of
  `--reasoning-effort` and says the supported ones depend on the model, but nothing outside the interactive
  `/model` picker says which (see "Effort levels" below).
- `--trust-folder` is deliberately not passed: it would trust a folder's hooks and MCP servers.
  Interactive sessions may ask about folder trust.
- Copilot also reads `GEMINI.md`, so review worktrees take that file from the base branch too.
- It prefers `COPILOT_GITHUB_TOKEN` for its own login; PR Patrol leaves that variable alone
  unless it holds PR Patrol's token. `GH_TOKEN` and `GITHUB_TOKEN` are removed.

## Effort levels (checked 2026-12-07)

What PR Patrol offers and checks for a model's effort, in the order it trusts them:

1. **The CLI itself.** `cursor-agent --list-models` names a model once per effort. Copilot refuses any effort when
   it picks the model (`auto`, or none). The levels an option accepts at all are read from `--help`: Claude Code's
   `--effort` line and Copilot's `[possible values: …]`.
2. **`agents.<agent>.modelEfforts`** in config.yaml: the user's own record, for a new model or a wrong entry below.
3. **`ModelEffortCatalog.swift`**, PR Patrol's record of the documentation:
   - Claude Code, from [model configuration](https://code.claude.com/docs/en/model-config#adjust-effort-level): Fable
     models, Opus 5.5, Sonnet 5.5, Haiku 5.5, Opus 5, Sonnet 5, Opus 4.8 and Opus 4.7 take `low`, `medium`, `high`,
     `xhigh`, `max`; Opus 4.6 and Sonnet 4.6 take `low`, `medium`, `high`, `max`; other models take none. A level the
     model doesn't take runs as the highest one at or below it. The aliases are recorded as the Anthropic API
     resolves them.
   - Grok Build, from xAI's [reasoning page](https://docs.grok.com/developers/model-capabilities/text/reasoning),
     which is about the API: `grok-4.7` and `grok-4.6` take `low`, `medium`, `high`, `xhigh`; `grok-4.5` takes `low`,
     `medium`, `high`; `grok-4.3` takes `none`, `low`, `medium`. Unconfirmed for the CLI.
   - Copilot: none recorded. GitHub's [supported models](https://docs.github.com/en/copilot/reference/ai-models/supported-models)
     says which models have a reasoning level to choose, not which levels. The servers decide per model; starting
     the CLI as an ACP server reports nothing about models before a session exists.

Where none of the three knows the model, every level the CLI lists is offered and the choice is marked as unchecked.

With no model chosen PR Patrol sends `--model default` (Claude Code, Grok Build) or `--model auto` (Copilot, Cursor)
rather than nothing, since with nothing each CLI reads the user's own saved choice, which its `/model` command
rewrites. Claude Code's docs say `--model default` is the account's default model; Grok Build's `default` is the id
`grok models` lists. Neither has been run that way here yet. An effort is always sent where the CLI has a setting
for it, and Copilot is given `--context default` for a chosen model; with `auto` it gets neither, as it refuses an
effort and isn't known to take a tier.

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
