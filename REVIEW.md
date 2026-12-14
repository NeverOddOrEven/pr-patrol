# Review instructions for PR Patrol

PR Patrol runs an agent CLI on other people's pull requests and posts to GitHub under the
user's name, often unattended. SPEC.md is the authority on behaviour. Assume every pull
request author is hostile.

## Severity

Important (fix before pushing) means one of:
- PR- or agent-controlled text gets past a safeguard, reaches a shell, prompt or command,
  loosens permissions, or exposes a token
- a post, resolve, approval or push that is duplicated, unasked, or ignores the user's choices
- work or state the user would miss is lost, or comes back
- domain logic gives a wrong result
- a UI freeze, broken layout, accessibility or keyboard gap, or a new departure from the
  surrounding screen's conventions
- a CLI capability or setting that is inconsistent across CLIs, silently ignored or unverified

Everything else is a Nit. Report at most five Nits and count the rest.

## Every review

- If the diff touches `Sources/`, `Tests/` or `Package.swift`, run `make test`. A failure is
  Important. If you could not run it, say so.
- For each Important finding, give the input or sequence of events that triggers it.

## Security

Flag:
- Agent- or PR-derived text (paths, branch names, titles and model names included) that
  reaches GitHub without `CommentRenderer.safe` and the render check, or is cut, joined or
  re-quoted after them. Text the user clicks to send counts, such as split PR titles and
  descriptions. Only text the user typed is exempt.
- A change to `Safeguards`, `GitHubMarkdown` or `RenderCheck` that allows more, lacks a
  hostile-input test, scans quadratically or recurses without a bound.
- A PR-controlled string put into a prompt, session contract or command unvalidated.
- A worktree file (`.prpatrol/` included) read without `SafeDirectory` and a size limit,
  trusted after a session, or opened with the default app.
- A shell string built from data, git run outside `GitRunner`, or a new agent config file
  missing from `AgentConfigSanitizer` or `MirrorManager.excluded`.
- Looser permissions for automatic runs, or a way for a repository or harness to set them.

## Workflows and state

- A new GitHub write records its attempt first and survives a kill without sending twice.
- A once-only guard is taken before the first `await`, released on every path, and state is
  re-read under it.
- Nothing without a click bypasses the gate, confidence floor, moved head, pending review,
  render check or the user's triage. Unticked findings and edits hold on every post path,
  retries included.
- Counters, concessions, split proposals and fix-session answers always wait for a click.
- Nothing automatic posts to, or queues on, a merged or closed pull request.
- An automatic post or reply that did not happen waits in Ready to Post.
- An approval never holds a post.
- What the user did or was told survives quit and crash.
- Sibling paths change together, or the diff says why not:
  - post, preview, retry, crash recovery
  - held reviews, answers, resolutions, split proposals
  - headless and attended runs
  - start, resume, take over, branch sessions, rebase
  - inline and fallback review

## Domain logic

- Unknown, failed or empty must not settle, delete, close, disable or overwrite anything.
  Check new `try?`, `?? []`, `?? 0`, `?? false`, and `!=` on nullable columns.
- A new `PRRecord` field is carried over in `SyncEngine.process`, and re-read in
  `StateStore.commit` if something else writes it.
- New fields in persisted JSON decode when absent. Shipped migrations are never edited, and
  new ones register last.
- Changing `DiffFingerprint`, quote normalisation, the marker format or a stored digest needs
  a plan for existing values.
- No worktree, branch or mirror is removed or reset without checking for unpushed work.
- No new per-PR network call in polling, unbounded pagination or read, or nested scan.
  Retries have a limit.
- A renamed or removed config key still loads from old files.

## UI

- No file, database, git, process or parsing work reached from a `body` or left on the main
  actor.
- No long or variable-height text in `LazyVStack`, `List` or `Form`.
- Polls and reloads assign only changed values. A `.task(id:)` id covers every input.
- A write has an in-flight guard, disables its control, shows progress and reports failure.
- GitHub or agent text renders through `Text(String)`, `SafeMarkdown` or `MarkdownView`,
  never `LocalizedStringKey`.
- Controls are reachable by keyboard. Icon-only ones have a label and `.help`. Text stays
  readable in light and dark.
- Unbounded content scrolls. A sheet or panel cannot push controls off screen.
- Reuse shared components and follow the surrounding screen's wording and casing. Don't
  report older inconsistencies.

A diff cannot show the running app. When UI changes, end with what to check by hand, and do
not say it works.

## Agent CLIs (Claude Code, Cursor, Copilot, Grok Build)

All four get the same bar. The aim is to use each fully, not their common subset.
- A capability added for one CLI is configurable: a validated key under `agents.<kind>` and a
  Settings control, following the others' conventions. `docs/agent-cli-notes.md` says where
  the other three stand.
- Don't remove or narrow one CLI's capability for symmetry.
- A setting a CLI cannot honour shows a note. It is never silently ignored.
- Behaviour PR Patrol exposes is set on the command line or environment, not left to the
  user's own CLI config.
- A change to permissions, sandbox, deny rules, trust or MCP covers all four, with argument
  tests.
- A new or changed flag is in that CLI's `--help`, or recorded in the notes with version and
  date.

## Tests and spec

- A behaviour change updates SPEC.md, without type names or paths.
- A logic change lives in `PRPatrolCore` with a test, including the failure case.

## Do not report

These are decided:
- Agents have full shell access and deny rules can be bypassed. Flag only a change that
  widens access.
- Open Session is unrestricted. Branch sessions can push and are unsandboxed.
- Reviews post automatically by default, and mentions notify.
- Code spans and blocks post as written. A user's click sends a render-check hold.
- Approve, Resolve, Send Reply and Rebase take one click.
- Autopilot starts no review on an approved pull request.
- A post cut short is never re-sent on its own, and queues come back paused.
- Migrations v13 and v15 register after v22.
- Threads are laid out eagerly, images are not loaded, and strings are not localised.
