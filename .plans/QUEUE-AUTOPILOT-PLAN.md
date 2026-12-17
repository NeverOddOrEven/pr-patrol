# PR Patrol — Queue Autopilot

Half of a split plan: this half holds only what is still to do, three gaps in Phase 6's interface found on 2026-12-17. Everything else (Phases 1 to 7 as built, the design, the tests, the decisions and the owner's answer that keeps the retry limit at two) is in `.plans/completed/QUEUE-AUTOPILOT-PLAN.md`. The sentences below are copied from that file unchanged.

The permission rules are applied correctly and tested (`Config.permissions(for:trigger:)`, `Permissions.forAutomaticReview`, `AutopilotPermissionTests`). What is missing is what Settings and the Autopilot entry say about them. All three gaps are in `Sources/PRPatrol/Views/`.

## Context and constraints

Copied from the completed plan, unchanged. The build bullets were written for the original build, whose branch `queue-autopilot` is no longer in the repository (it was merged into `main` locally, not pushed). A fix needs a branch of its own; the rules about not touching the main checkout, running the app with its own home and never pushing still hold.

### The ask

"Start reviews before I get there." The review queue is overloaded and AI-written pull requests wait longest to be picked
up. PR Patrol should have the agent's review done, and normally posted, before the owner opens the pull request, and
spend the owner's attention only where judgement is needed.

### Owner's decisions that these items depend on (2026-12-08)

- **Permissions: configurable, two separate settings.**
  - A new **`auto` permission mode**, usable for any review: each tool's own classifier decides each tool call.
    Autopilot runs default to it.
  - A separate **Sandbox commands** switch, off by default, global and per repository. When on, each tool's OS sandbox
    is turned on (network off, writes only in the worktree), and the contract tells the agent the limits so it doesn't
    spend the review fighting them. The owner's worry is that a sandbox will be too restrictive for real reviews, so it
    stays opt-in and the classifier is useful on its own.

### Decided after the Phase 1 review (2026-12-09, with the owner)

1. **Autopilot never loosens permissions.** An automatic review runs the tighter of the mode autopilot asks for and
   the mode a review the owner starts would get in that repository, ordered restricted, `auto`, standard, allow-all.
   A restricted repository (or a global restricted) stays restricted. Standard and allow-all become `auto`.
2. **The autopilot permission layer holds only the mode and the sandbox switch.** It can turn Sandbox commands on,
   never off. Folders, websites and the allowed and denied commands always come from the repository and global
7. **An Autopilot entry under Activity** shows running automatic reviews, the ones waiting for a place, and the ones
   up next with a countdown. The countdown is true: a timer polls the repository when a settle time ends.

### Verified before planning (2026-12-08)

Agent permission flags, **verified 2026-12-08** against `--help`, vendor docs, an injection-style probe and a real
headless review of the sandbox repository each (details, quotes and sources in `docs/agent-cli-notes.md`):

| Tool (installed) | Classifier (`auto`) | Sandbox | Headless when it refuses | Decision |
|---|---|---|---|---|
| Claude Code 2.1.339 | `--permission-mode auto --permission-prompts none`; deny rules hold | `--settings` with `sandbox.enabled`, `allowUnsandboxedCommands: false`, `failIfUnavailable: true` and `network.deniedDomains: ["*"]` (without the last, network stays open) | refused, reported as `permission_denied` with `decision_reason_type: "classifier"`; the run continues | **keeps `auto`**; sandbox complete (writes also allowed in per-user temp folders) |
| Copilot 1.0.122 | `--allow-all-tools --assisted-approval`; deny rules hold. Headless only: an interactive session refuses to start with it | `--sandbox`: writes outside the worktree blocked; **network stays open** (only `sandbox.userPolicy.network.allowOutbound: false` in the user's `settings.json` closes it) | refused, a failed tool call ("no interactive user response was available"); the run continues | **keeps `auto`** headless; a terminal session gets standard prompting. Sandbox is **filesystem only** |
| Cursor 2026.12.04 | `--auto-review` (refused with `--force`). **Drops `.cursor/cli.json` deny rules** (`curl` ran, twice); refusals don't appear in the stream | `--sandbox enabled`: complete, but **only with `--auto-review`**; with `--force` it does nothing | refused silently (a tool call that never completes); the run continues | **falls back to standard**, except with Sandbox commands on, where it runs `--auto-review --sandbox enabled` (deny rules held there). Standard + sandbox: not available |
| Grok Build 2.0.13 | `--permission-mode auto` (in `--help`); not signed in, never run | `--sandbox <profile>` or `enabled` (in `--help`); docs say `read-only` and `strict` are a no-op on macOS | unknown | **unverified: standard**, sandbox not available |

Every vendor calls its classifier probabilistic and not a security boundary. Claude Code drops broad allow rules in auto
mode and puts sub-agents through the same classifier; its classifier requests go to Sonnet 5 and count toward token
usage on Enterprise plans. Copilot's judge costs about 0.1 AI credits a request. In every probe the classifier let
through what the prompt asked for and refused what only a file asked for, which is the case that matters here; the
models also often declined on their own first.

### How to start the build (the bullets that still bind)

- **Branch and worktree.** Build on branch `queue-autopilot`, in a worktree of your own outside the repository folder:
  `git worktree add ../pr-patrol-queue-autopilot queue-autopilot`. Never in the main checkout, where other sessions
  work: no checkout, reset, stash or commit there, and never move `main` while it is checked out anywhere. If the branch
  is already checked out somewhere, stop.
- **Run the app with its own home** (`-prpatrolHome <path>`), so that this branch's migration never touches
  `~/PRPatrol`. Verify against GitHub only on the sandbox repository, `NeverOddOrEven/pr-patrol-sandbox`.
- **At the end:** a full `make test`, a build, and the run of the app and the `CrashProbe` crash run (Phase 7), all on the
  sandbox repository. Fast-forward `main` locally only if `git worktree list` shows `main` is not checked out anywhere
  (`git merge-base --is-ancestor main queue-autopilot`, then `git branch -f main queue-autopilot`). Otherwise leave the
  branch ready and give the owner `git merge --ff-only queue-autopilot` to run in the main checkout. Never push.

## What is still to do

Each item quotes the plan's own words from the completed file ("Design", "Permissions" and "Your Move and rows"), then says what was found missing. File and line numbers are as of `32dea40` on `main`.

### (a) Settings and Run Options show where the permissions came from and when the cap applied

From "Permissions" in the design:

> - `autopilot.permissions`: its own small type holding `mode` (default `auto`) and `sandbox`, not a
>   `PermissionsOverride`. The repository's autopilot value comes before the global one. The result is then capped
>   (`Permissions.forAutomaticReview`, pure; House Standards' Suggest rules pass runs under it): the mode is the tighter of it and the mode a manual review of the
>   repository resolves to, ordered restricted, `auto`, standard, allow-all, and `sandbox` is on if either has it on.
>   Every list comes from the repository and global layers. Settings and Run Options show the source and say when the
>   cap applied ("restricted, the repository's; autopilot asked for auto").

**Found 2026-12-17: not built.** `Permissions.Automatic.note` (`Sources/PRPatrolCore/Config/Permissions.swift:18`) builds the sentence ("restricted, the one a review you start has; autopilot asked for auto") when the cap applied, and the only reader is a test (`Tests/PRPatrolCoreTests/AutopilotPermissionTests.swift:88-93`, `theCapSaysWhichModeHeldItBack`). `Config.permissions(for:trigger:)` (`Sources/PRPatrolCore/Config/Config.swift:94`) keeps only `.config`, so the sentence is thrown away before any view. Settings shows fixed footer text, the same whatever the settings are: `Sources/PRPatrol/Views/SettingsView.swift:122` (General → Autopilot) and `Sources/PRPatrol/Views/RepositorySettingsView.swift:254` (Repositories → Autopilot). Run Options reads only the manual layer (`Sources/PRPatrol/Views/RunOptionsSheet.swift:104`), shows no source for permissions, and the file has no reference to a trigger or to autopilot. The cap itself is applied and tested; what is missing is the display of it.

### (b) The "Sandbox not available" notes for autopilot's own mode and sandbox

From "Permissions" in the design:

> - `PermissionsConfig.sandbox: Bool` (default `false`), overridable per repository. It maps to each tool's sandbox flag.
>   A tool without one, or one that fails Phase 1, shows "Sandbox not available for <tool>" in Settings and Run Options
>   and runs unsandboxed. It isn't refused. Copilot's shows "network not blocked", and the contract's sandbox section
>   then leaves network out for it. Cursor's needs `auto`, so under standard it is "not available".

**Found 2026-12-17: built for the manual layer only.** The notes come from `AgentPermissionSupport.resolve(...).notes` (`Sources/PRPatrolCore/Agents/AgentPermissionSupport.swift`) and are shown for the manual layer in Settings → Tools (`Sources/PRPatrol/Views/AgentSettingsView.swift:204-209`) and in Run Options (`Sources/PRPatrol/Views/RunOptionsSheet.swift:105-112`). Autopilot's own Permissions picker and Sandbox commands switch in Settings (`Sources/PRPatrol/Views/SettingsView.swift:115-118`), and the repository's own pair (`Sources/PRPatrol/Views/RepositorySettingsView.swift:241-249`), show no note. An automatic review does resolve its permissions through the same function when it launches (`Sources/PRPatrolCore/Runs/RunCoordinator.swift:389-390`), so for a tool with no sandbox it runs unsandboxed and nothing in Settings says so. The same is true of the notes that `auto` falls back to standard (Cursor without the sandbox, Grok Build), which matter most here because autopilot's mode defaults to `auto`; the plan's "Settings say so" (Permissions, the bullet on a tool whose `auto` mapping fails verification) covers them.

### (c) Why a settled pull request hasn't started: counting the places in use

From "Your Move and rows" in the design, the Autopilot entry's "Up next" group:

>   - *Up next*: candidates but for the settle time, each with a countdown to `contentChangedAt + settleHours`
>     ("Reviews in 00:02:01"). One whose time has passed says why it hasn't started: no free place and how many are
>     ahead, the daily limit, the screen locked or polling paused.

**Found 2026-12-17: partly built, the count is too narrow.** `AppModel.whyNotStarted` (`Sources/PRPatrol/Views/AutopilotView.swift:171`) compares `automaticRuns.count` (line 178; `Sources/PRPatrol/App/AppModel+Autopilot.swift:11-16`, which counts only running headless reviews with an automatic trigger that were not taken over) with `review.maxConcurrent`. Places are taken by every headless run, the user's own included (`RunCoordinator.runHeadless`, `Sources/PRPatrolCore/Runs/RunCoordinator.swift:1592`, through `acquireSlot` at :1564-1565). With a manual headless run holding a place, the reason can read "Starts after the next poll." when no place is free, until a poll queues the review. The daily limit, the pending review and the paused-polling reasons are built and correct. Minor.
