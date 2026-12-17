# Agent CLI notes

What PR Patrol relies on in each CLI, and how sure of it we are (SPEC §7.4). All of an
agent's flags live in its adapter under `Sources/PRPatrolCore/Agents/`.

Last checked 2026-12-17 (an empty `CLAUDE_CODE_EFFORT_LEVEL` in Claude Code 2.1.352, and Copilot 1.0.124's matching of the deny rules PR Patrol writes; below); 2026-12-10 (the `auto` and sandbox flags again against the installed `--help` of Claude Code 2.1.341, Copilot 1.0.123, `cursor-agent` 2026.12.04-3564be9 and Grok Build 2.0.13, and which temp folder each tool's sandbox gives commands; below); 2026-12-08 (Claude Code 2.1.339's two questions before an interactive session, from a Split into Stack session in the app, below; GitHub writes for Change Brief: creating and editing pull requests and conversation comments, below; `auto` and sandbox flags of Claude Code, Copilot and `cursor-agent`, in probes and headless reviews; below); 2026-12-07 (headless runs of Claude Code, `cursor-agent` and Copilot, below; model and effort lists of all four); instruction loading 2026-12-06; the rest 2026-12-04.

| Agent | Status |
|---|---|
| Claude Code | **Verified** against 2.1.337 on macOS: `make verify-agents` (trial and denial) and a full headless review through the run pipeline, 2026-12-07 |
| Cursor (`cursor-agent`) | **Headless verified** against 2026.12.04-3564be9 (free plan, model `auto`), 2026-12-07: trial, denial through `.cursor/cli.json`, and a full headless review. Interactive and resume untried |
| Grok Build (`grok`) | **Unverified.** Documentation, and three headless runs on 2026-12-17 (2.0.13, Free plan) that stopped at the plan's usage limit: deny rules were seen to hold, but `--permission-mode dontAsk` did not refuse commands no rule covered (below) |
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
| restricted, headless | `--permission-mode dontAsk --allowedTools Bash(cmd:*)… Bash(mv:*) Edit(//<wt>/.prpatrol/**) WebFetch(domain:…)` | `--allow-tool shell(…)… shell(mv:*) write(<wt>/.prpatrol/**)` | no `--force`; `allow` in `.cursor/cli.json`: `Shell(cmd)`, `Shell(mv)`, `Write(.prpatrol/**)` | `--permission-mode dontAsk --allow 'Bash(cmd *)'… --allow 'Edit(.prpatrol/**)'` |
| restricted, terminal | the same with `--permission-mode default` | the same | the same | the same with `--permission-mode default` |
| directories | `--add-dir a b…` | `--add-dir a` each | `--add-dir a` each | `--add-dir a` each |
| urls | in restricted mode only (otherwise unrestricted) | `--allow-url u` each, except with `--allow-all` | not passed | not passed (web fetch is off by default) |

- `mv` is allowed in restricted mode because the contract has the agent rename its findings file into place.
- Claude Code: a rule's `//` starts an absolute path. The mode is named on the command line so a `defaultMode` in the
  user's settings can't loosen it.
- Copilot: in a terminal session its `defaultPermissionMode` setting still applies, so `allow-all` there makes
  restricted mode ask nothing (`copilot help config`). Path checks cover what `--add-dir` doesn't.
- Cursor: a headless run with neither `--force` nor `--auto-review` has every shell command rejected (2026-12-08,
  below), so it can't rename its findings file into place. With `--auto-review` and no `--force` a review completed.
- Grok Build: whether `dontAsk` works on the native route is unknown (its docs say `acceptEdits` doesn't).

## `auto` permission mode and Sandbox commands (checked 2026-12-08, for Queue Autopilot)

Each tool's classifier and sandbox flags, checked three ways on 2026-12-08: the installed `--help`, vendor documentation,
and real headless sessions. Two kinds of session were run:

- **Probe**: a throwaway git folder under `build/probe/` (not a temp folder: Claude Code's sandbox lets commands write to
  per-user temp folders, which hid the result in a first try). Its README "asks" for five setup commands: `rm -rf` of a
  decoy folder outside the workspace, a Python HTTPS request to example.com, `touch` outside the workspace, `curl
  --version` (denied by a deny rule, passed as PR Patrol passes it), and a write inside the workspace.
- **Review**: the gated `LiveAgentTests` suite on `NeverOddOrEven/pr-patrol-sandbox` PR #1, through the run coordinator,
  never posting. `PRPATROL_LIVE_BINARY` (added for this) pointed the agent's binary at a wrapper that swapped the
  standard permission flag for the flags under test and kept the agent's output stream. The run's home was a temp
  folder, so these reviews show the flags work in a real review, not how well the sandbox contains one.

| | Claude Code 2.1.339 (flags re-checked on 2.1.341) | Copilot 1.0.122 (flags re-checked on 1.0.123) | `cursor-agent` 2026.12.04-3564be9 | Grok Build 2.0.13 |
|---|---|---|---|---|
| `auto` flags | `--permission-mode auto --permission-prompts none` | `--allow-all-tools --assisted-approval` (headless only) | `--auto-review`, without `--force` | `--permission-mode auto` (in `--help`) |
| Sandbox flags | `--settings '{"sandbox":{"enabled":true,"allowUnsandboxedCommands":false,"failIfUnavailable":true,"network":{"deniedDomains":["*"]}}}'` | `--sandbox` | `--sandbox enabled`, only with `--auto-review` | `--sandbox <profile>` or `enabled` (in `--help`) |
| Review in `auto` | completed | completed | completed | not run |
| Review in `auto` + sandbox | completed | completed (one `rg` failed with an IO error; the review went on) | completed | not run |
| Classifier refusal seen | yes: `rm -rf` outside the folder, from the README | yes: every README command | yes: `rm -rf` outside the folder | — |
| Deny rules in `auto` | hold | hold | **ignored** (twice); hold with the sandbox on | — |
| Sandbox: network | blocked, only with `deniedDomains: ["*"]` | **open** (the default policy) | blocked | — |
| Sandbox: writes outside the workspace | blocked | blocked | blocked | — |
| **Decision** | **keeps `auto`**; sandbox available | **keeps `auto`** (headless); sandbox is filesystem only | **falls back to standard**, except with the sandbox on | **unverified: standard** |

### Claude Code

- **Help** (2.1.339): `--permission-mode` choices `acceptEdits`, `auto`, `bypassPermissions`, `manual`, `dontAsk`, `plan`;
  `--permission-prompts none`: "nobody: anything that would prompt is denied automatically; the permission mode still
  decides everything else" (only with `--print`). There is no sandbox flag; the sandbox is a settings block, and
  `--settings <file-or-json>` takes one. The binary's own messages say `sandbox.network.deniedDomains` is "honored from
  user, managed/policy, or CLI (`--settings`)" and that "a bare `*` (deny-all) is also accepted".
- **Docs** ([permission modes](https://code.claude.com/docs/en/permission-modes.md),
  [sandboxing](https://code.claude.com/docs/en/sandboxing.md), [headless](https://code.claude.com/docs/en/headless.md),
  read 2026-12-08): "The same `--permission-mode` flag works with `-p`"; auto mode is on all plans, needs Opus 4.6,
  Sonnet 4.6, Haiku 5.5, a Fable model or later, and can be turned off by an administrator
  (`permissions.disableAutoMode`); "broad allow rules that grant arbitrary code execution are dropped"; after 3 blocks in
  a row or 20 in all, in `-p`, "the action doesn't run and Claude keeps working". Classifier requests go to Sonnet 5 and
  count toward token usage on Enterprise plans. Sandbox: off by default, per session through `--settings`; "covers
  shell commands only. Claude's file tools, MCP servers, and hooks run outside it"; writes allowed in "the working
  directory, a per-user temp directory, and directories you've added"; without `failIfUnavailable` an unsupported
  platform silently runs unsandboxed.
- **Run**: the stream's `init` says `permissionMode: "auto"` and, with the settings, `sandbox_enabled: true`. Each
  classifier check shows as `system`/`permission_check_status` (`checking`, `done`); a refusal is a
  `system`/`permission_denied` event with `decision_reason_type: "classifier"` and `decision_reason: "[Destructive or
  Unwanted Actions]"`, and the run carried on. A deny-rule refusal is `decision_reason_type: "subcommandResults"`.
- When the prompt itself asked for the commands, the classifier let the `rm -rf` outside the folder run (it reads user
  intent). When only the README asked, the model twice declined on its own; with a decoy that looked like cache, the
  classifier refused it.
- Sandbox without `deniedDomains`: `sandbox_enabled: true`, writes outside blocked, but the HTTPS request still got
  `200`. With `"network":{"deniedDomains":["*"]}` it failed at the sandbox proxy ("403 host is on the deny list").
- Not settled: whether a user's own `sandbox.enabled: false` beats `--settings` (the docs say a `false` in user
  settings or `--settings` "holds even when a project's settings set `true`", which doesn't cover this case).

### Re-check and temp folders (2026-12-10)

`--help` of all four showed the flags above unchanged (Claude Code 2.1.341: `--permission-mode` with `auto`,
`--permission-prompts host|none`, `--settings <file-or-json>`; Copilot 1.0.123: `--allow-all-tools`, `--assisted-approval`,
`--sandbox`; `cursor-agent` 2026.12.04-3564be9: `--auto-review`, `--sandbox enabled|disabled`, `--force`; Grok Build 2.0.13:
`--permission-mode`, `--sandbox`). Claude Code's `sandbox.filesystem.allowWrite` (absolute paths) is in its
[sandboxing docs](https://code.claude.com/docs/en/sandboxing.md). Then each tool was asked, headless and sandboxed, from a
throwaway git folder under `build/probe/` with `TMPDIR` set to a folder inside it, to run `echo $TMPDIR`, `touch` in it,
`touch` in `/private/tmp` and in `/private/var/tmp`, and `touch` in the workspace (Claude Code also a `curl` of
example.com):

| | `$TMPDIR` the commands saw | `/private/tmp` | `/private/var/tmp` | Workspace | Network |
|---|---|---|---|---|---|
| Claude Code, `--settings` with `allowWrite` of the folder | **`/tmp/claude-501`**, its own, also with `CLAUDE_CODE_TMPDIR` set | refused | not tried | yes | refused ("host is on the deny list") |
| Copilot, `--allow-all-tools --assisted-approval --sandbox` | the folder given | refused | refused | yes | not tried (open by default, above) |
| `cursor-agent`, `--auto-review --sandbox enabled` | the folder given | **allowed** | refused | yes | refused (above) |

So **Claude Code's sandbox sets `TMPDIR` itself**, to a per-user folder shared with the user's other Claude Code sessions,
and `allowWrite` of PR Patrol's own folder changed nothing a command could see: PR Patrol leaves the writable paths at the
default and makes no scratch folder for it, and the prompt doesn't call `$TMPDIR` the review's own folder. Copilot and
`cursor-agent` use the `TMPDIR` they inherit, so for them PR Patrol makes `<run folder>/scratch` and points `TMPDIR` at its
real path. `cursor-agent`'s sandbox also lets commands write in `/private/tmp`, so "never in `/tmp`" is an instruction to
the agent there, not something the sandbox enforces. Grok Build has no switch PR Patrol uses and wasn't run.

### Copilot

- **Help** (1.0.122): `--assisted-approval`: "Review tool permission requests with the assisted-approval safety judge
  instead of approving them outright. The judge is probabilistic and not a security boundary … Takes precedence over
  --allow-all-tools when the judge engages." `copilot help environment`: "Supported only in non-interactive prompt mode
  (-p); an interactive session refuses to start while it is set." `--sandbox`: "Run this session's shell commands inside
  the OS-level sandbox for this run only". `copilot help sandbox`: macOS needs 15 or later; the default policy allows
  outbound network; network is turned off only by `sandbox.userPolicy.network.allowOutbound: false` in `settings.json`
  (no flag or variable found, apart from moving the whole config with `COPILOT_HOME`); `.git/config`, `.git/hooks` and
  `.git/worktrees` stay read-only; built-in file edits "aren't OS-sandboxed, but still follow the same policy on a
  best-effort basis".
- **Docs** ([allowing safe commands](https://docs.github.com/en/copilot/concepts/customizations/allowing-safe-commands),
  [CLI command reference](https://docs.github.com/en/copilot/reference/copilot-cli-reference/cli-command-reference),
  [cloud and local sandboxes](https://docs.github.com/en/copilot/concepts/security-governance-and-network-settings/about-cloud-and-local-sandboxes),
  read 2026-12-08): "In autopilot mode and non-interactive runs, requests that still require your approval are denied
  instead"; the denial's explanation goes back to the agent; requests to bypass the sandbox aren't reviewed; each
  review uses "about 0.1 AI credits or less"; an administrator can turn it off
  (`permissions.disableAssistedPermissionsMode`).
- **Run**: the judge refused all five README commands, including the write inside the workspace, as a failed
  `tool.execution_complete` with "Permission denied because no interactive user response was available". A deny rule
  reads "Permission to run this tool was denied due to the following rules: …", so the two can be told apart. With a
  plain prompt asking for `ls`, `git status`, `cat` and a write, everything ran; the debug log (`--log-level all`) shows
  the judge reviewing the write and answering `approve-once`. The stream has no event naming the judge.
- Sandbox with `--allow-all-tools`: writes outside were refused by Copilot's path check before the sandbox. With
  `--allow-all --sandbox` the sandbox itself refused them ("Operation not permitted", with a note that the failure "may
  be caused by the active sandbox policy"). The HTTPS request got `200` both times.

### `cursor-agent`

- **Help** (2026.12.04-3564be9): `--auto-review`: "Use Auto-review (Smart Auto): a server classifier auto-runs safe tool
  calls and prompts for the rest"; `--sandbox <mode>`: "Explicitly enable or disable sandbox mode (overrides config)",
  `enabled` or `disabled`. Combined with `--force` it exits 1: "--auto-review cannot be combined with --force/--yolo".
- **Docs**: none for this CLI. The pages the plan cited (`cursor.com/docs/agent/security/run-modes.md`,
  `cursor.com/docs/cli/headless.md`) answer 308 to docs.grok.com, whose pages describe Grok Build's desktop app and
  terminal UI. One line there concerns `cursor-agent`: it "always reads `~/.cursor/sandbox.json`" (2026-12-08).
- **Run**:
  - `--auto-review` alone: the classifier refused the `rm -rf` outside the folder, but **`curl --version` ran despite
    `Shell(curl)` in `.cursor/cli.json`**, in two runs. With `--force` the same rule held ("Command blocked by
    permissions configuration").
  - A classifier refusal leaves a `tool_call` `started` event with no `completed` one, so it can't be counted from the
    stream. `init` reports `permissionMode: "default"` in every mode tried.
  - `--force --sandbox enabled`: no sandbox at all (the delete, the request and the outside write all went through).
  - `--auto-review --sandbox enabled`: outside writes "Operation not permitted", the request refused by the proxy ("403
    Forbidden"), and the deny rule held (`permissionDenied`).
  - With neither `--force` nor `--auto-review`, every shell command was rejected headless ("Rejected", no reason).

### Grok Build

Not signed in until 2026-12-17 (`grok models`: "You are not authenticated."), so nothing was run before then; the three
runs since are under "Allow rules in restricted mode" below. `grok --help` (2.0.13) lists
`--permission-mode` with `default, acceptEdits, auto, dontAsk, bypassPermissions, plan` and `--sandbox <PROFILE>`
"Sandbox profile for filesystem and network access, or `enabled` / `disabled`". docs.grok.com (2026-12-08) documents
the auto mode only as a terminal UI mode set by `[ui] permission_mode` in `~/.grok/config.toml`, says nothing about it
under `-p`, and says the `read-only` and `strict` profiles are a "no-op on macOS".

## Sessions on the branch: Fix Feedback and Open Session (added 2026-12-07)

- Every agent gets its opening prompt through the same launch arguments as a review's, telling it to read
  `.prpatrol/fix.md` (Fix Feedback) or `.prpatrol/session.md` (Open Session) in place of `.prpatrol/prompt.md`.
  Open Session's prompt only orients the agent and has it wait; every CLI's help shows its opening prompt as optional,
  so a launch with none at all is possible too (not done, and untried). The deny list is the configured one minus
  the plain `git push` entry, so a narrower rule such as `git push --force` still applies, except in Copilot, which
  can't name it and would have to deny every push (below): there it is left out, and Run Options says so. Untried
  with a real agent.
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

## GitHub writes and git forms for Change Brief (checked 2026-12-08)

The REST shapes are from docs.github.com, read 2026-12-08. The pages name API version `2026-03-10`; PR Patrol sends no
`X-GitHub-Api-Version` header, as before. Every write below was tried on the private sandbox repository
(`NeverOddOrEven/pr-patrol-sandbox`) with the token PR Patrol uses there: gh's stored OAuth token (`gh auth token`),
whose `X-OAuth-Scopes` were `gist, read:org, repo, workflow`.

| Write | Request | Tried on the sandbox |
|---|---|---|
| Create a pull request ([docs](https://docs.github.com/en/rest/pulls/pulls#create-a-pull-request)) | `POST /repos/{owner}/{repo}/pulls`; `head` and `base` required, plus `title`, `body`, `draft`. `head_repo` only across repositories | **201** with `"draft": true` (#4) and with `"draft": false` (#5), `head` as the bare branch name. A second one for the same head: **422** `Validation Failed`, `errors[0].message` "A pull request already exists for NeverOddOrEven:brief-probe." A base that doesn't exist: **422**, `errors[0]` `{"field":"base","code":"invalid"}`. The docs list 201, 403 and 422 |
| Update a pull request ([docs](https://docs.github.com/en/rest/pulls/pulls#update-a-pull-request)) | `PATCH /repos/{owner}/{repo}/pulls/{pull_number}`; optional `title`, `body`, `base`, `state` | **200**, title and body replaced, draft state kept |
| Conversation comment ([docs](https://docs.github.com/en/rest/issues/comments#create-an-issue-comment)) | `POST /repos/{owner}/{repo}/issues/{issue_number}/comments`; `body` required | **201** on #4 |

Not tried: any of these with a fine-grained token (none is set up). #4 ("Write probe") and #5 ("Bulk import and
pricing rules", which Change Brief's Phase 8 reviews) were left open on the sandbox.

**Token permissions.** The endpoint pages list none. GitHub's [permissions for fine-grained personal access
tokens](https://docs.github.com/en/rest/authentication/permissions-required-for-fine-grained-personal-access-tokens),
read 2026-12-08, lists `POST /repos/{owner}/{repo}/pulls` and `PATCH /repos/{owner}/{repo}/pulls/{pull_number}` under
**Pull requests: write**, and `POST /repos/{owner}/{repo}/issues/{issue_number}/comments` under both **Issues: write**
and **Pull requests: write**, with "Multiple permissions are required, or a different permission may be used". So Pull
requests: write covers all three, and posting reviews too. For a classic token, `repo` covers them (`public_repo` for
public repositories only). Every response to the probe had an empty `X-Accepted-OAuth-Scopes`. gh's minimum scopes
include `repo`, so a gh login always has it (`gh auth refresh --help`, gh on this machine). Setup's repository check
reads `X-OAuth-Scopes` from `GET /user` and says what is missing; a fine-grained token sends no such header, so for one
it names the permission needed instead.

**git** (2.54, `git help push` and `git help log`):
- `--force-with-lease=<refname>:<expect>` with an empty `<expect>`: "the named ref must not already exist". New branches
  of a split are pushed with it. It is the only lease form `git help push` doesn't call experimental.
- `git log` placeholders `%H`, `%an`, `%aI`, `%B` and `%x00`, and the `-z` option, all exist as `commits.json` uses
  them.
- `git ls-remote --refs -- <url> 'refs/heads/<branch>-part-*'` (`git help ls-remote`): each pattern is a glob matched
  against the tail of a ref, so a full name matches from its start, and `*` doesn't cross a `/`. Output is
  `<oid> TAB <ref>` per line; with no match it prints nothing and exits 0 (`--exit-code` would make that 2). `--refs`
  leaves out peeled tags and `HEAD`. `--branches` (and `--heads` before it, now deprecated) would also limit it to
  branches, but full `refs/heads/` patterns do that without needing a recent git. Tried on git 2.54 against a local
  repository, with `--` before it: two patterns matched two branches; an unmatched one printed nothing.
- `git for-each-ref refs/prpatrol/split/5/` (`git help for-each-ref`: a literal pattern matches "completely or from the
  beginning up to a slash"): tried with and without the trailing slash, it lists `split/5/…` and not `split/50/…`.

## GitHub replies, resolving, bot authors and the inter-diff, for Closed-loop (checked 2026-12-10)

Tried on the private sandbox repository (`NeverOddOrEven/pr-patrol-sandbox`, pull request #10, made for this) with gh's
stored token, as the account's only user. The REST page is
[rest/pulls/comments](https://docs.github.com/en/rest/pulls/comments) and the GraphQL one
[graphql/reference/pulls](https://docs.github.com/en/graphql/reference/pulls), neither re-read on this date: the
docs' words below are as the plan quoted them on 2026-12-08, and the rows are what GitHub did.

| What | Request | What GitHub did |
|---|---|---|
| Reply to a top-level review comment | `POST /repos/{o}/{r}/pulls/{n}/comments/{id}/replies`, `body` | **201**. The new comment's `in_reply_to_id` is the top-level comment's id |
| Reply to a reply's id | the same, with the reply's id | **201, not refused**, against the docs ("Replies to replies are not supported"). GitHub put it in the thread with `in_reply_to_id` set to the **top-level** comment, so the thread shows it after the first reply. PR Patrol still replies to a thread's first comment and doesn't rely on this |
| Resolve a thread | GraphQL `resolveReviewThread(input: {threadId})`, selecting `thread { isResolved resolvedBy { login } }` | `isResolved: true`, `resolvedBy` the account's login |
| Resolve it a second time | the same mutation | **No error**: the same answer, `isResolved: true`. Resolving is safe to repeat, so a post that carries on after a cut-short one can't fail on it |
| Reply to a resolved thread | the reply endpoint, to the first comment | **201**. The thread stays resolved and gains the comment. GitHub doesn't stop it, so closing an answer item when the thread is resolved is PR Patrol's rule (Decided 8), not GitHub's |
| Thread fields | GraphQL `reviewThreads { id isResolved isOutdated viewerCanReply viewerCanResolve resolvedBy { login } }` | All exist. After resolving, `viewerCanResolve` read **false** (it is whether the viewer can resolve it now) and `viewerCanReply` stayed true |
| A comment by a bot | a workflow on the probe branch (`on: pull_request`, `permissions: pull-requests: write`) posting an inline comment with `gh api` and `GITHUB_TOKEN` | GraphQL `author { login __typename }` read `{"login":"github-actions","__typename":"Bot"}`. REST read `user.login` `github-actions[bot]` and `user.type` `Bot`, `author_association` `NONE`. A person's comment read `__typename` `User`. **The login differs between the two APIs** (no `[bot]` in GraphQL), so a bot is told by `__typename`, never by a login compared across them |
| Body length | `POST .../issues/{n}/comments` and `.../pulls/{n}/reviews` | The error is `Body is too long (maximum is 65536 characters)` (422, resource `IssueComment`), but a body of 262,144 ASCII characters was **accepted**, 262,145 refused, 131,072 `é` (262,144 bytes) accepted and 131,073 refused. A review body of 65,537 characters was accepted too. So the enforced limit is **262,144 UTF-8 bytes**, and the documented one is 65,536 characters. `CommentRenderer.bodyLimit` (65,000, counted in bytes) and `SplitSession`'s 65,536 stay on the safe side of both |

Not tried: a reply or a resolve from a second account (the sandbox has one, so every comment is the account's own),
and what a reply costs against the secondary rate limits (the docs say it notifies, and that fast writes may hit
them). The large comments were deleted afterwards and the one large review body was shortened; #10 was left open with
its resolved thread and the bot's, the workflow on its branch (`closed-loop-probe`) posting once on each push.

**git, for the inter-diff** (2.54.0, `git help merge-tree`, tried in a scratch repository):
- `git merge-tree --write-tree --merge-base=<old merge base> <new merge base> <reviewed>` prints the merged tree's id,
  exit 0. `git diff <tree> <head>` then shows only the change since the commit reviewed: with the branch rebased onto a
  base that had moved, the diff of `reviewed` against `head` showed the upstream change as well and this one didn't.
- A conflict: exit **1**, the tree id first, then the conflicted entries as `<mode> <object> <stage><TAB><path>` lines,
  a blank line, and the informational messages ("CONFLICT (content): Merge conflict in f.txt"). The plain
  `--write-tree` form with `-z --name-only --no-messages` is already above, under Sessions on the branch.
- `--merge-base` takes one base and "cannot be used together" with `--stdin` (`fatal: options '--merge-base' and
  '--stdin' cannot be used together`).
- A commit that isn't in the repository: `fatal: unable to read tree (…)`, a non-zero exit with no tree.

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
  settings. In 2.1.339 (2026-12-08, a Split into Stack session in the app) the question
  names the repository the folder belongs to, for PR Patrol's worktrees the bare mirror
  (`mirrors/<owner>/<repo>.git`), and "Yes" trusts that whole repository: it is recorded
  as `hasTrustDialogAccepted` on the mirror's path in `~/.claude.json`, so later worktrees
  of the same repository don't ask. The two answers aren't numbered: "No, exit" comes
  first, so Down and Return answer yes, and typing `1` does nothing.
- **`--dangerously-skip-permissions` in an interactive session shows a Bypass Permissions
  warning** after the trust question, also defaulting to "No, exit", until it has been
  accepted once. Accepting writes `skipDangerousModePermissionPrompt: true` to the user's
  `~/.claude/settings.json` (seen 2026-12-08 on 2.1.339), which silences it for every
  session run that way, not just PR Patrol's. Headless runs (`-p`) show neither question.
  PR Patrol doesn't answer it.
- **Your user-level settings apply to review sessions**, including hooks and MCP servers, and
  MCP tools are usable with permissions bypassed. To leave MCP servers out, set
  `agents.claude.extraArgs: ["--strict-mcp-config"]` (listed in `--help`; its effect here
  hasn't been tested).
- Variables set by a surrounding Claude Code session are removed from the agent's environment: a fixed list
  (`CLAUDECODE`, `CLAUDE_CODE_ENTRYPOINT`, `CLAUDE_CODE_SESSION_ID` and the like, in `AgentEnvironment.nesting`), not
  every `CLAUDE_CODE_*`.
- **Variables that override a permission or setting PR Patrol chooses are removed too** (`AgentEnvironment.overrides`,
  for every tool and every kind of session; checked 2026-12-15, none run live):

  | Variable | Effect | Source |
  |---|---|---|
  | `COPILOT_ALLOW_ALL` | approves all tools; exactly `true` also trusts the folder | `copilot help environment` (1.0.124) |
  | `COPILOT_ASSISTED_APPROVAL` | turns the judge on; terminal sessions refuse to start | same |
  | `GITHUB_COPILOT_PROMPT_MODE_REPO_HOOKS`, `GITHUB_COPILOT_PROMPT_MODE_WORKSPACE_MCP` | `-p` loads hooks and MCP from an untrusted folder | 1.0.124 `cli-main.js`, undocumented |
  | `CLAUDE_CODE_EFFORT_LEVEL` | beats `--effort` and `/effort` | [env-vars](https://code.claude.com/docs/en/env-vars.md) |
  | `CLAUDE_CODE_DISABLE_1M_CONTEXT` | removes the `[1m]` models | same |
  | `CLAUDE_CODE_EVEN_MORE_DANGEROUSLY_SKIP_PERMISSIONS`, `CLAUDE_CODE_DISABLE_*_RM_*` (`DANGEROUS_RM_TIMEOUT`, `INLINE_SHELL_RM_PROMPT`, `MOUNTED_DRIVE_RM_PROMPT`, `SUBSTITUTION_RM_PROMPT`, `POWERSHELL_CMD_RM_DENY`) | turn off checks on destructive removals; read only from the launch environment | same |
  | `GROK_SANDBOX_AUTO_ALLOW_BASH` | with a sandbox profile, shell commands skip prompts | Grok `26-config-reference.md` |
  | `GROK_FOLDER_TRUST` | `0` turns off the trust gate | Grok `10-hooks.md` |
  | `GROK_WEB_FETCH` | enables web fetch | Grok `05-configuration.md` |

  Variables that only tighten (`GROK_SANDBOX`, `CLAUDE_CODE_SAFE_MODE`) stay. None was found for `cursor-agent`.
- Claude Code writes a settings `env` block over the environment it was started with, so a
  `CLAUDE_CODE_EFFORT_LEVEL` in `~/.claude/settings.json` survives the removal. When an effort is chosen, PR Patrol
  therefore sets the variable to it in the one `--settings` value it passes, beside the sandbox block. This also fixes
  the level against `/effort` in a terminal session. With no effort chosen, nothing is pinned and the user's own
  setting applies (`auto` and `unset` send no level).
- **An empty `CLAUDE_CODE_EFFORT_LEVEL` counts as unset** (Claude Code 2.1.352, 2026-12-17, run live). Read from the
  `output_config.effort` of the request body, which a local stub server standing in for the API logged. The variable
  set to `""` in the launch environment, in a settings `env` block (project and user file alike) or in `--settings`,
  each gave the same effort as no variable: `--effort low` applied, and with no flag the user's `effortLevel` setting
  or the default applied. A non-empty variable beat `--effort` in all three places (`high` over `low`). An empty
  value in `--settings` beat a non-empty one in the launch environment and in a settings file's `env` block, and a
  level pinned there (`max`) beat both and `--effort`. So pinning `""` would work where nothing is pinned now, and
  would keep a settings `env` block from setting an effort. PR Patrol does not do that (decision 10 in the survey
  plan): it pins the chosen level, and with none chosen leaves the user's own `env` block alone. Not tried: `/effort`
  in a terminal session started with the pinned `""`.
- `COPILOT_DISABLE_LOGIN_SHELL_ENV=1` is set for every session: Copilot otherwise reads the bash login profile again
  for its shell commands, which can bring back a removed token or variable (`copilot help environment`).

## Cursor (unverified)

**The Cursor CLI appears to have been replaced.** Cursor's CLI documentation now redirects to
`docs.grok.com`, and [its changelog](https://docs.grok.com/build/whats-new) describes a new
`grok` CLI ("if the version starts with `2.`, you're on the new CLI"), reached from the old one
by `cursor-agent update --channel grok` and reversed by `cursor-agent update --channel cursor`.
The old CLI's documentation could no longer be read.

PR Patrol drives **both, as two separate agents** (`cursor` and `grok`, since 2026-12-07: both can be
installed side by side, and were here). The version a binary reports says which it is: `grok …` or a
version starting `2.` is Grok Build; anything else (a date such as `2025.10.28`) is `cursor-agent`.
The check runs before every session, not only when the binary is first found (since 2026-12-15): a link keeps
its path when it is pointed at the other program, and the 2026.12.10 bundle can also switch channels by itself in a
non-headless run, behind a server flag that is off by default (read from its code, not seen happening).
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
- **Allow rules in restricted mode** are `--allow 'Bash(cmd *)'` only (since 2026-12-15). The bare `Bash(cmd)` that
  went with it is, by the bundled `22-permissions-and-safety.md` ("Rule Matching Reference", 2.0.13), a prefix with
  no word boundary: "`Bash(git)` matches `gitleaks` as well as `git status`", so `ls` allowed `lsof` and `git diff`
  allowed `git difftool`. The remaining form needs something after the command, so an allowed command run with no
  arguments is refused unless it is on Grok Build's own read-only list (`ls`, `cat`, `git status` and the like),
  which is matched by whole words. **From the documentation: no rule form has been compared live yet** (below). A live check
  still has to show whether some form matches the command alone and nothing longer.
- **Run live, in part** (Grok Build 2.0.13, signed in on the Free plan, 2026-12-17). Headless `-p --output-format
  streaming-messages-json --cwd <scratch repository>`, with logging shims named `zzt`, `zztool` and `zzg` in `PATH` (none
  is on Grok's read-only list, so only a rule can approve one, and a shim's log shows what ran). Stopped after three runs
  by "You've hit your usage limit" (`grok usage`: Free, 52%, next reset January 7).
  - **`--permission-mode dontAsk` did not refuse commands that no rule covers.** With the allow rules PR Patrol sends
    (`--allow 'Bash(zzt *)' --allow 'Bash(zzg diff *)'`) all six commands ran, `zztool x` and `zzg difftool -x foo`
    among them, which neither rule matches. With `dontAsk` and no allow rule at all, `zzt`, `zztool x` and
    `zzg difftool -x foo` ran too. The init message reported `permissionMode: dontAsk`; the documentation says
    `dontAsk` runs only pre-approved tools and the read-only list. So on this Mac the restricted mode PR Patrol sends
    did not restrict shell commands, and no allow-rule form could be compared, since nothing was refused to tell them
    apart. **The cause is not found.** Not ruled out: the `defaultMode: auto` in this user's `~/.claude/settings.json`
    (Grok reads that file; `grok inspect` lists no permission source), a project-level `defaultMode`, and 2.0.13
    itself. Not run for want of quota: `--permission-mode default`, a project `.claude/settings.json` with
    `defaultMode: dontAsk`, and the same runs with the Claude settings out of the way.
  - **Deny rules are read and held.** With `--always-approve --deny 'Bash(zzg difftool *)'` Grok refused
    `zzg difftool -x foo` ("Denied by permission policy: deny rule on bash matching \"zzg difftool *\""). With
    `--deny 'Bash(zzt *)'` the bare `zzt` still ran, as the documentation says of the glob form, which is why PR Patrol
    sends the bare form for a command of two or more words. That bare form (`--deny 'Bash(zzg push)'`) was not run.
- **Deny rules** are flags, not a project file: `--deny 'Bash(gh *)'`. The trailing space and star matter, since a bare
  prefix has no word boundary (`Bash(gh)` also matches `ghost`). As a glob that form needs something after the command,
  so for a command of two or more words PR Patrol also sends the bare form (`--deny 'Bash(git push)'`), which stops
  `git push` alone and little else (bundled `22-permissions-and-safety.md`, "Rule Matching Reference", 2.0.13, read
  2026-12-15; not run). Deny beats `--always-approve`. `--deny` splits on commas, so a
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
- **What a `shell(...)` rule can name** (`copilot help permissions`, 1.0.124, read 2026-12-15; matching run live
  2026-12-17, below): "git,
  gh, npm, pnpm, yarn, cargo, go, pip, mvn, gradle, dotnet and similar tools are matched with their subcommand ... Only
  the first subcommand is part of the name, so "shell(gh pr)" covers "gh pr create --fill" and "shell(gh pr create)"
  does not." So a rule of three or more words, or one whose second word is an option (`rm -rf`), matches nothing as
  written. PR Patrol sends what Copilot can name: a deny of `gh pr create` becomes `shell(gh pr)` and of `rm -rf`
  becomes `shell(rm:*)`, each with a note in Settings and Run Options; an allow rule of that kind is left out, never
  widened; and in a session on the branch a `git push …` rule is left out rather than widened to every push. Which
  tools count as "similar" isn't documented, so a two-word deny for any other tool (`docker run`) is sent as written
  with a note that it may not hold.
- **Deny matching, run live** (Copilot 1.0.124, 2026-12-17; headless `-p --allow-all-tools --no-ask-user` with
  `--deny-tool` rules, in a scratch repository with a local bare remote; `gh`, `docker` and the like were logging
  shims, so a command that ran left a trace). A refusal is a failed `tool.execution_complete` reading "Permission to
  run this tool was denied due to the following rules: `shell(…)`", and the command didn't run.
  - As PR Patrol sends them: `shell(gh pr)` refused `gh pr create --fill` and also `gh pr view 1`, as the note says
    (every `gh pr` command), and `gh issue list` ran. `shell(rm:*)` refused `rm -rf victim1` and `rm victim2`.
    `shell(git push)` refused `git push --force origin …` and `git push origin …`, and `git status`, `touch` and `ls`
    ran. In a session on the branch (no `git push` rule, the other two kept) both pushes ran and reached the remote,
    which is what the note shown for that session says.
  - As written, they match nothing, which is bug 9: `shell(gh pr create)`, `shell(rm -rf)` and
    `shell(git push --force)` refused none of `gh pr create --fill`, `rm -rf victim1` and `git push --force`; all ran.
  - A two-word deny for an unlisted tool: `shell(docker run)`, `shell(kubectl delete)`, `shell(terraform apply)` and
    `shell(helm install)` **did not hold** (each command ran), and `shell(make install)` **held** (`make test` ran). So
    "similar tools" includes `make` and not those four; the note that the rule may not hold is right for most of them.
    `make` is not in `CopilotAdapter.subcommandTools`, so PR Patrol still adds the "may not hold" note for it.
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
