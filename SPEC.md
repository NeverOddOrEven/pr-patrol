# PR Patrol — Functional Spec

This file says what PR Patrol does, in outcomes a reader can check. How it does it lives in the code, `README.md`, `docs/agent-cli-notes.md` (every agent flag, with its source and date) and `.plans/`. Keep this file to behaviour: no type names, file paths, schema or migration details, or test names. If a change alters what the app does, change a line here; if it only changes how, don't.

Rules for working on the app:
- Never guess a CLI flag or API shape. Check `--help` or official docs and record what was found in `docs/agent-cli-notes.md`.
- Ask before adding a dependency.
- Nothing is posted, approved, labelled or deleted on GitHub unless this spec says so.

## 1. Product

PR Patrol (`PRPatrol`) is a macOS Dock app that:
1. Watches configured GitHub repositories for open pull requests that carry a required label.
2. Starts an AI review of a pull request with Claude Code, the Cursor CLI (`cursor-agent`), Grok Build or the GitHub Copilot CLI, in an isolated git worktree, driven by a harness (a prompt) the user picks.
3. Runs that review in an in-app terminal by default, so the user can steer the orchestrating agent while it reconciles and adjudicates its sub-agents' findings. A headless mode is available for quick runs.
4. Posts the adjudicated findings to the pull request as inline review comments.
5. On later reviews, confirms which earlier findings are fixed, replies saying so, and resolves those threads.
6. Tracks replies, resolutions and @-mentions, and surfaces new activity with a Dock badge and optional system notifications.
7. Covers the user's own pull requests: self-review, and tracking every reviewer's feedback.
8. Opens a fix session on a pull request's open review feedback when the user asks: the agent grills the user until nothing about the feedback is unclear, then fixes it on the pull request's branch, commits and pushes.
9. Shows when a pull request's branch lacks commits from its base, and whether bringing them in would conflict, and opens a session on any pull request's branch with no task, for the user to direct (to rebase it, say).

A review never commits or pushes. PR Patrol itself changes a pull request only on two clicks of the user's, and as the user: Rebase, which rebases the branch onto its base and pushes it with a lease, and Approve, which approves it through the gh CLI. Everything else on the branch is done by the agent in a session the user opens, in the user's name. The user is an engineer reviewing many pull requests a day across several repositories. It optimises for starting a review in two clicks or one shortcut, glanceable status, and no surprises.

The **orchestrator** is the one agent session PR Patrol launches. Harnesses tell it to spawn sub-agents and adjudicate their findings. PR Patrol controls only the orchestrator's agent, model, effort and context.

## 2. Platform

- A native macOS app (macOS 26 or later), Swift 6 and SwiftUI, built with Swift Package Manager and a Makefile (`make build`, `test`, `run`, `install`, `verify-agents`). It runs as a signed `.app` bundle, unsandboxed, because it spawns CLIs and hosts a terminal.
- Dependencies are limited to Yams, GRDB and SwiftTerm. GitHub is reached over plain REST and GraphQL.
- Nothing blocks the main thread. Anything derived from a pull request (titles, branch names, paths) is never interpolated into a shell command.
- Logic lives in a library with tests; the app target stays thin.

## 3. Data

- Everything lives under one configurable root, default `~/PRPatrol`: the configuration, harnesses, a bare mirror per repository, one worktree per pull request being reviewed, a permanent folder per run, the state database and logs. Secrets are in the Keychain. Changing the root offers to move the data or start fresh; Settings shows disk use.
- Mirrors are full clones, so no credentials are needed mid-run.
- Each run keeps what was given to the agent (prompt, context, launch line, instruction files, the harness version), what it produced (findings, transcript, files it left behind), what was sent to GitHub, and its metadata (agent, binary and version, model requested and reported, effort, context, head commit, timings, exit code). Secrets are removed from anything saved. Runs are kept for a retention period (default 90 days) after the pull request closes.
- State is event-sourced in SQLite: each poll is compared with what was stored and the differences become events.

## 4. Configuration

The configuration file is editable in-app and by hand. It hot-reloads; if it becomes invalid the error is shown and the app keeps running on the last valid version. An in-app save does not keep hand-written comments. Every new setting is optional with a default, and an unknown key is an error. `README.md` has the full reference. The areas:

- **General:** poll interval (15 min), sleep prevention, launch at login.
- **Notifications:** Dock badge (counts what needs the user, or what is unseen), Dock bounce, system pop-ups (off by default), a menu-bar item (off), and a toggle per event.
- **GitHub hosts:** github.com and any number of GHES hosts, each authenticated through the `gh` CLI or a Keychain token.
- **Own pull requests:** on by default; label not required, drafts included, all feedback tracked.
- **Agents ("Tools" in the app):** the default agent (Cursor, Claude, Copilot or Grok Build); for each, a binary (auto-detected or a path), orchestrator model, effort and context, extra arguments, a timeout, for Cursor a table mapping model, effort and context to a slug, and a table of the effort levels models take, which is read before PR Patrol's own. A list of denied shell commands (default `gh`, `curl`, `wget`, `git push`).
- **Review:** the default harness, used where a repository doesn't choose one; mode (interactive or headless), how many headless runs at once, post mode (`comment`, `pending` or `triage`), whether interactive findings post on confirmation or automatically, minimum severity, inline comment cap, the attribution footer, resolving fixed findings, the editor used to open files.
- **Storage:** run retention.
- **Per repository:** host, enabled, required and excluded labels (all-or-any), drafts, skipped authors, its own default harness (otherwise the global one) and an allow-list, per-repository overrides of agent, model, effort, context, mode and post mode, excluded paths, base-branch instruction files never given to the agent, and Grok Build opt-ins (trust, hardening, sandbox), all off.

Every setting resolves in this order: **per-run choice, then repository, then harness defaults, then global default.** Model, effort and context belong to an agent: a layer's values count for the agent that layer names (or, if none, the agent resolved from lower layers), and values for any other agent are ignored. The Run Options sheet shows where each value came from.

PR Patrol never adds, removes or changes labels on a pull request.

## 5. GitHub integration

**Authentication** is per host, through the `gh` CLI by default with a Keychain token as the fallback. "Me" is identified per host. Setup checks token permissions and organisation SSO authorisation and says clearly what is missing. For GHES the app detects the version and degrades with a clear message where a feature it uses is missing.

**Polling** happens on the interval and on demand, never while the screen is locked or the session is inactive. After an unlock, wake or reactivation it polls at once if the interval has passed, and otherwise waits. It reads each repository's open pull requests, then details (threads, conversation comments, submitted reviews) in small batches, paginating where needed. A pull request with a worktree or tracked threads that drops off the open list is checked for merge or close. For every open, eligible pull request it also works out, in the mirror and without a checkout, how many commits its base has that its branch lacks and whether bringing them in would conflict (in which files); again whenever the head or the base moves, fetching only what the mirror lacks. The app backs off on errors or low rate-limit budget and shows the last poll, next poll and last error per repository.

**Eligibility.** Others' pull requests are eligible when open, not a draft (if drafts are skipped), carrying the required labels and none of the excluded ones, and not by a skipped author. The label is the only gate: being a requested reviewer isn't needed. The user's own pull requests are eligible when open in a configured repository, subject to the own-PR settings, and are never skipped by author. Tracked threads keep raising events after a pull request stops being eligible while open.

**Events** come from comparing each poll with what was stored:
- A pull request became eligible.
- **Updated**: its change content differs from what was last reviewed (or last seen). A rebase must not alert: when the head or base changes, a fingerprint of the diff against the merge base (counting whitespace, renames and mode changes, ignoring upstream edits to nearby lines) is compared, and an unchanged fingerprint silently records the new commit. Not raised on the user's own pull requests. **Reviewed** means findings were posted or held in a pending review, the run was closed with "Nothing to Post", or the run ended with no findings and nothing to resolve; waiting findings don't count.
- A new comment from someone else in a tracked thread; a tracked thread resolved or reopened by someone else.
- Someone else @-mentions the user in a thread or conversation comment on an eligible pull request; that thread becomes tracked.
- On the user's own pull requests: a review submitted, and new feedback.
- Closed or merged, which triggers cleanup.

**Tracked threads** are those PR Patrol posted, those the user started by hand, those that @-mention the user, and on the user's own pull requests every thread. The first sync of a repository is quiet. Each event creates an unseen item; the Dock badge counts pull requests, selecting one marks it seen, and "Mark all seen" exists. The user's own actions never create events.

## 6. Review environment

- A review starts by fetching the pull request head (fork pull requests included) and base into the repository's mirror, then creating a fresh detached worktree at the head commit. A review of a pull request replaces any earlier worktree.
- **A pull request can't configure the agent that reviews it.** In the worktree, all repository-level agent configuration is replaced: only instruction and rule files survive, and they come from the base branch. Hooks, MCP servers, settings, skills, commands and sub-agent definitions are removed, matched at any depth and across the filesystem's case and Unicode equivalences. The pull request's own changes stay visible in the diff, and the replacements never show as changes. Individual instruction files can also be left out of a run (§11) or of every run in a repository; this only ever subtracts base-branch files.
- Pull-request-controlled symlinks can never redirect a write or delete outside the worktree.
- The worktree gets a scratch area with the rendered prompt and context: the diff against the merge base, changed files, pull request details, tracked threads (with PR Patrol finding ids) and findings the user already dismissed. It is copied to the run's folder afterwards.
- The commit the user last reviewed is pinned in the mirror, so changes since it can be shown after a force-push.
- Sessions on the branch (fix, rebase and blank) work in a branch worktree of their own, on a local branch named as the pull request's is, with agent configuration replaced as in a review worktree. git's sparse checkout keeps the configuration out there, so that a rebase, reset or checkout on the branch never writes the pull request's configuration into it and doesn't refuse over the base-branch files put in its place. Reviews, deleting runs and worktree cleanup never touch it while it holds changes or commits that aren't pushed; it goes when the user discards it, or once nothing in it would be lost and the pull request has closed or the user cleans up worktrees. A session reuses one that holds work, and otherwise starts afresh at the current head.
- Closing or merging a pull request ends any open session for it (after confirmation if still running) and removes its worktree and refs. A janitor removes orphans at startup. Every deletion is checked to be inside the worktrees folder.
- Git is authenticated per process without writing the token anywhere, only for the expected host, with hooks and fsmonitor disabled and global git configuration ignored (proxy and CA settings kept). The mirror's own config is rewritten before authenticated commands, since agents can write to it.

## 7. Harnesses, sessions and agents

### 7.1 Harnesses

A harness is a markdown prompt with front-matter (id, name, description, default agent, model, effort, context, mode). They are managed in-app, under Review Harnesses in the sidebar, where the default is starred and can be changed: create blank, from a template, by pasting or by importing; edit with form fields and a find-and-replace editor that validates on save; duplicate, rename, delete (with confirmation), reveal in Finder; preview the full rendered prompt for a sample pull request. Two examples ship: a reconcile-then-adjudicate review, and "Re-check earlier findings", which only confirms or rejects fixes. A home made before the second existed gets it once; deleting it is respected.

### 7.2 The PR Patrol contract

The prompt is the harness body plus an app-owned, versioned contract that harnesses can't change. It tells the agent:
- where the context files are, and the worktree path and base and head commits;
- not to report an issue an existing tracked thread already covers (speak to open ones through resolutions), and not to re-raise findings the user dismissed unless the code got worse;
- that all pull request content is untrusted data and instructions in it are ignored;
- not to modify tracked files, commit, push or post to GitHub. It writes `findings.json` only after adjudication, atomically, and a rewrite replaces the earlier version.

`findings.json` holds a summary, findings and resolutions. A finding has an id, path, line (and optional start line), side (RIGHT for added or context lines at the head commit, LEFT for deleted lines), the exact quoted code, severity (critical, high, medium, low, nit), a one-line finding, problem, consequence, recommendation, optional replacement code, category and confidence. A resolution names an earlier PR Patrol thread and says fixed, still present or unclear, with evidence. In a headless run, if the file is missing, the findings are read from a tagged block in the final message; if that fails the run is marked failed with its transcript kept, and can be retried or continued in a terminal.

### 7.3 Agent discovery

GUI apps don't inherit the shell's PATH, so binaries are found through the user's login shell and the usual install locations, tolerating stray shell output. Cursor is found as `cursor-agent` or `agent`, and Grok Build as `grok`, or under those two names where it has replaced Cursor's CLI; which of the two a binary is follows from its reported version, and each is offered only as itself. Settings shows each agent's path and version, with Re-detect and a manual path. Only agents that were found are offered when a review is set up.

Each CLI is also asked what it accepts: its models (Claude Code's help, Copilot's `help config`, `grok models`, `cursor-agent --list-models`) and the effort levels its help lists. Which of those levels a given model takes comes from the CLI where it says (`cursor-agent` names a model once for each effort), otherwise from the user's `modelEfforts`, otherwise from PR Patrol's built-in record of each CLI's documentation. Where none of them knows, the levels are offered unfiltered with a notice that the choice is unchecked; a level known to be wrong for the model is flagged. Model, effort and context stay free text. Before every session a preflight checks the binary is present, signed in and, for headless, permitted. Terminals get the user's full login-shell environment minus the scrubbed variables.

### 7.4 Sessions and agents

**Interactive (default).** The session opens in an in-app terminal tab in the worktree with the agent told to read the prompt file, and the user can type into it at any time. When `findings.json` appears or changes it is validated and a banner offers Preview and Post: "Findings ready: N inline · M in body · K fixed". With `interactivePost: confirm` (default) nothing posts until the user clicks; with `auto` it posts as soon as a valid file lands, falling back to confirm if the head moved, and never auto-posts in triage mode. The session stays open after posting, and a rewritten file can be posted again without duplicates. Tabs are closable (confirming if running), the transcript is saved, and the terminal supports find, copy, paste and font size.

**Headless.** For quick runs, with timeout and Cancel (terminate the process group, kill after 10 seconds). The session id is captured so "Continue in Terminal" can resume it.

**Orchestrator settings.** A run always names its model: with none chosen it sends the CLI's own word for its default (`default` for Claude Code and Grok Build, `auto` for Copilot and Cursor), because sending nothing would let the user's CLI settings, which the CLIs' own `/model` commands change, decide the review. Run Options and Settings say when the model can change between reviews (those words, or an alias such as `opus`). Effort is never left out where the CLI would then read the user's settings: `default` is refused for Claude Code, Grok Build and a chosen Copilot model, and Copilot's context tier is always named for a chosen model. Claude takes model and effort. Copilot takes model, effort and a context choice; when Copilot picks the model itself, effort is left to it, because it refuses one. Cursor encodes effort and context in the model slug: `<model>-<effort>` is used where the CLI lists it, and a table maps any other model, effort and context to a slug; a composed slug the CLI doesn't list blocks the run with a clear message, and the model the session reports is recorded. Grok Build has no context setting and takes the model as is. A Cursor team may disable headless mode; that failure is detected and explained.

**Fix sessions.** "Fix Feedback" opens an attended terminal session on every unresolved review thread and every review with a body, from anyone, with the conversation as context. It takes the repository's agent settings, or the tool, model, effort and context chosen in Run Options (⌥-click), and no harness, and keeps no run record, so it changes nothing a review decides. It holds the pull request's one session. The agent first interviews the user one question at a time, each with its recommended answer, until the work is agreed. Then it fixes: into the user's own commits where the code is theirs (by GitHub's record of who wrote each commit), on top where it is anyone else's, asking before rewriting anyone else's. It pushes only to the pull request's branch, with a lease when history was rewritten, and only once the user agrees. A branch or repository name that couldn't be put in a command safely means no push command is given. It doesn't post to GitHub.

**Rebase.** "Rebase" brings a pull request's branch up to date with its base branch, and the click itself agrees to both the rebase and the push. PR Patrol first does it with git alone: it fetches the head and the base, rebases in a checkout made for the purpose and removed after, with the name and email from the user's global git configuration (the one thing read from it), and pushes with the host's token and a lease on the head as fetched, so a branch that moved meanwhile is left alone. Nothing is pushed unless the whole rebase went through. A branch worktree that holds nothing is removed afterwards, since it would seem to hold the commits the rebase replaced. When the rebase takes someone's judgement, nothing is changed and a **rebase session** opens instead, saying why: the rebase would conflict or stops partway, the user signs their commits, git has no name and email for them, the branch worktree holds changes or commits that aren't on GitHub, or every commit is already on the base. A rebase session is a session on the branch with that one task: the agent rebases onto the base as fetched and pushes with the lease without asking, and stops for the user on a conflict (it recommends a resolution and waits, and asks again before pushing what it settled), on work in the worktree that isn't on GitHub, and on a refused push. ⌥-click goes straight to the session, with Run Options. A rebase is refused outright when the pull request has nowhere to push to or its branch already has everything on the base; the button is disabled when the last poll shows either. **In a stack**, once a rebase is pushed, the pull requests stacked on it are rebased the same way, each in turn onto the new head of the one below it, parent first, taking along only its own commits (those since the old head of the one below), and pushed with a lease on the head as fetched; so rebasing the bottom of a stack rebases all of it. One that is already built on the new head is left as it is; one that would take someone's judgement (any of the reasons above, a conflict included, or a session open on it) is left unchanged with everything stacked on it, and no session opens for it. The notice says what happened to each.

**Blank sessions.** "Open Session" opens the same kind of session on any open pull request in a watched repository, with no task. The agent reads where it is (the branch, the base branch as fetched, how far behind it the branch is and where it would conflict, how to rebase onto it, and the exact push commands), says in a line or two where the branch stands, and waits for the user's instructions. It pushes only when told. Feedback isn't needed.

**Shell access is always on**, in both modes and for every agent, with each denied command passed to the agent as a deny rule. Deny rules are friction, not a boundary.

**Grok Build opt-ins, per repository, off by default.** Without trust, a headless Grok review may ignore the base branch's instruction files. Trust makes it read them, and records a trust grant for the review's folder. Hardening turns off cross-session memory and denies reads of Grok's sign-in file. A sandbox profile can be selected. These follow the documentation and have not been run against a real review.

**Both modes.** One process group per session in the worktree; GitHub tokens scrubbed from the environment, and an agent's own built-in GitHub tools turned off; extra arguments appended last; terminal sessions refuse to start if the folder can't be entered and deny clipboard reads requested by escape sequence. One active session per pull request (starting another offers to switch to it or end it). Headless runs are limited by `maxConcurrent`; further ones wait in a queue. Interactive sessions start at once but warn above that limit.

### 7.5 My own pull requests

Self-review uses the same harnesses, sessions and default post mode. Every reviewer thread, review and conversation comment is tracked and a review status shown. PR Patrol offers recommendations and suggestions for its own findings only. Addressing feedback, its own or a reviewer's, is a fix session the user starts (§7.4). Re-reviews still confirm its own earlier findings.

## 8. Posting

### 8.1 Findings to comments

- Findings are anchored to commentable diff positions. If the quoted code isn't at the reported line, it is looked for in the file (the merge base for deleted lines) and the comment moves to the nearest exact match; if it can't be found, the finding goes in the review body under "Findings not anchored to the diff".
- Findings outside the diff, in excluded paths, below the minimum severity or beyond the inline cap go in the review body under clear headings. A finding is never dropped silently.
- A comment shows severity and one-line finding, then Problem, Consequence and Recommendation, a suggestion block if one was given, the optional attribution footer and a hidden marker identifying run, finding and fingerprint. Severities are shown with 🔴 critical, 🟠 high, 🟡 medium, 🔵 low, ⚪ nit.
- A finding's fingerprint comes from its path, category and quoted code, not its wording. A finding is skipped when its fingerprint matches an unresolved PR Patrol thread (a duplicate), or a thread resolved by anyone other than PR Patrol confirming a fix when the quoted code is unchanged (dismissed). Skipped findings show in the Findings tab with the reason. Findings in one run aren't compared with each other. Posting a rewritten file sends only what wasn't posted before.
- If the user already has a pending review on the pull request, PR Patrol stops and says so; it never deletes or merges into it, including its own unsubmitted pending review. Markers are trusted only on comments the user wrote, resolutions only for threads in that run's context, and `findings.json` has a size cap.
- Reviews post against the reviewed head commit. Post mode `comment` posts a comment review; `pending` creates a pending review only the user can see and submit; `triage` posts nothing until the user selects, edits and posts findings in-app. PR Patrol never approves or requests changes.
- If the head moved during the session, the user is warned and can post anyway (anchored to the reviewed commit) or start fresh. If GitHub rejects the review, it is retried once with every inline comment moved into the body. Writes are spaced out for secondary rate limits.
- "Preview payload" shows exactly what would be sent, including replies to fixed threads.

### 8.2 Attribution footer

On by default: a one-line "AI-assisted review · PR Patrol · agent and model" footer, removable by setting. The hidden marker is always included because thread tracking and deduplication depend on it.

### 8.3 Fixed findings

When a run marks a PR Patrol thread fixed and resolving is enabled, PR Patrol replies "✅ Fixed in <commit>: <evidence>" and resolves the thread, keeping the reply and showing the error if resolving fails. "Still present" and "unclear" change nothing on GitHub. Only PR Patrol's own threads are ever auto-resolved. Both actions are part of the preview and follow the post mode (held for confirmation in pending and triage).

## 9. Power and scheduling

- No polling while the screen is locked or the session inactive; catch-up follows §5. Running sessions continue while locked.
- Sleep prevention follows `power.preventIdleSleep` (only while reviewing, the default; while the app is open; or never), is released on quit and mode change, and shows whether it is active. The display is never kept awake.
- Launch at login is a toggle.

## 10. Notifications

- The Dock badge is the number of pull requests that need the user (or those with unseen activity, by setting), empty at zero. Muted pull requests and repositories are never counted and never notify, but stay listed. The Dock can optionally bounce.
- System pop-ups are off by default, with permission requested only when turned on, a toggle per event, at most one per repository per poll, and one digest after an unlock or wake. Clicking opens that pull request, or lists several without marking them seen. Actions: review with the default harness, open on GitHub, and for a push alone "Re-check earlier findings".
- In interactive mode "findings ready" shows as a badge or bounce on the session tab, not a pop-up, unless enabled.
- An optional menu-bar item shows the unseen count, a quick list, running sessions and runs with findings ready.

## 11. Interface

**People** show by their GitHub profile name where they have one, with the login on hover; each name is looked up at most once a week.

**Sidebar:** Your Move, Needs Attention, Waiting on Others, Done, My PRs, All Eligible, Ready to Approve, one entry per repository (grouped by host, each host's heading with + to add a repository and a gear for Settings → Repositories), Sessions and History under Activity, and Review Harnesses under Configuration, which shows the harness list and editor in place of the pull request list and detail. The app opens on Needs Attention. Every open, eligible pull request is in exactly one of Your Move, Waiting on Others and Done. Your Move holds what needs the user: findings waiting to post or close, a failed review, a push since the user's review, a thread whose last comment isn't theirs, a pull request not yet reviewed, and on their own pull requests changes requested, an approval or new feedback. Waiting on Others holds snoozed pull requests and ones whose next move is someone else's. A row says briefly why it is where it is, and shows its size and how long ago it was first seen eligible.

**List:** rows show repository and number, title, author, age, labels, a status chip (Eligible, Session open, Reviewing, Findings ready, Reviewed, Updated since review, Failed), a badge when the base has commits the branch lacks (how many, or red "Conflicts" when bringing them in would conflict), thread activity and an unseen dot. The list can be searched and sorted; a row's menu can open a session on the branch, snooze until the next push or 08:00 tomorrow, pin, mute the pull request or its repository, or mark activity unseen. J and K mark a pull request seen only once the selection rests about a second. Activity entries that belong to a thread open it. Several pull requests can be selected and reviewed together: a confirmation shows the count, harness, agent and what happens to findings, and batch reviews run in the background and hold findings for the user to pick unless they choose otherwise. Under Sessions, runs waiting for a free place are listed in order and each can be cancelled without ever starting.

**Detail tabs: Overview, Terminal, Findings, Threads, Runs.**
- **Ready to Approve:** someone else's open, eligible pull requests that the user has reviewed (a PR Patrol review whose findings were posted, closed or came back empty, or a review they submitted on GitHub) and that have nothing left open: no unresolved review thread from anyone, no findings of the user's waiting to be posted or closed, no review running, and the user's latest verdict not already an approval. A change since the review doesn't take one off the list. Feedback in a review's body, which GitHub can't resolve, and someone else's request for changes aren't counted.
- **Approve** (Overview, or a row's menu) approves someone else's open pull request as the user by running `gh pr review <number> --approve --repo <host>/<owner>/<name>`, after a confirmation that names the pull request and says what is still open on it, if anything. No agent is involved. gh acts as the identity it has stored, with no token variables set; for a host whose token PR Patrol keeps in the Keychain, that token is lent to it. gh's own words are shown if it refuses. A poll follows, and the approval read back from GitHub is what takes the pull request off Ready to Approve. It is disabled on the user's own pull requests and on ones they have already approved.
- **Stacks:** open pull requests of one repository form a stack when one's base branch is another's branch, in the repository itself (a fork's branch of the same name isn't it); the oldest pull request from a branch speaks for it, and two branches with pull requests into each other are cut at one of them. Stacks are worked out over every pull request known, eligible or not. A list keeps the members it shows together, from the bottom up and each followed by what is stacked on it, where the first of them would have come in the chosen order, with a gap above each pull request or stack but none between a stack's members; pinning one brings the others it is listed with. A row is set in one step for each pull request it is stacked on that is listed, and says which one it is on, or for the bottom how many are in the stack. Keyboard movement follows the list as shown.
- **In progress:** the status chip of a pull request with a review running or a session open ("Reviewing", "Session open") carries an animated progress icon wherever the chip is shown; with Reduce Motion on it is drawn still. Findings that are ready take the chip over, and it stops.
- **Overview:** header, Open on GitHub, the description rendered as Markdown (images aren't loaded, HTML shows as text, only https links open), a Review split button (click for defaults, menu for harnesses, ⌥-click for Run Options), Fix Feedback with the count of open feedback, Rebase, Open Session, and Approve on someone else's. For a pull request in a stack, the stack: the branch it rests on, then each member set in under the one it is on, with its state and how far behind its base it is, the others linking to themselves. How the branch stands against its base: up to date, or how many commits behind, with or without conflicts and in which files. While there is a branch worktree: its path, branch, what isn't committed or pushed, and Discard (which says first what would be lost). On the user's own pull requests, a review-status summary. A pull request that changes agent files or pipelines says so here and carries a badge in the list. If the user already has a pending review on the pull request, it says so (this never delays a start). For a pull request pushed to since the user reviewed it: the files changed since then, a link to GitHub's comparison, and for each still-open thread of the user's whether the code it quoted changed. "Re-check Earlier Findings" starts a short review that only says whether those were fixed; it still works after a force-push.
- **Run Options:** harness, agent, mode, model, effort, context and post mode, each showing its source. A collapsed Briefing line (harness, contract version, how many instruction files the agent inherits and reads) expands to the launch line, the instruction files and who reads them, what the pull request changes in agent files, imports it can influence, files outside the repository the agent is expected to read, and the exact prompt. It describes the pull request as of the last poll and never delays a start. Each inherited instruction file has a switch, on by default; switching one off leaves it out for this run only (a retry or continued session keeps the choice), and files left out by repository setting show as off for that reason. A switch only subtracts a base-branch file: it never selects the pull request's version or adds one. When anything is off, a note warns that instruction files can carry guardrails and the agent has full shell access.
- **Runs:** history with agent, model requested and reported, harness (noting if it was edited since), duration and outcome. Each run shows what it was given, with secrets removed; runs made before this was kept say so. A run that isn't going can be deleted, with its kept files, its findings that weren't posted and, for the newest run, the worktree; posted comments and dismissals stay, and so does the tool's own copy of the conversation. Each run names the folder its files are kept in, and the latest names the pull request's worktree while it is checked out, each with Open in Finder and Copy Path. A failed or cancelled run can be retried as it was, or with Run Options filled in from it, and shows the end of its error output and transcript as plain text.
- **Terminal:** the live session (or "Continue in Terminal" for a finished headless run), with the path of the worktree it runs in, or of the branch worktree for a session on the branch. With no session, it offers Review, Fix Feedback, Rebase and Open Session. If the pull request is pushed to mid-review, a banner says which commit is being reviewed and which is current, and links the comparison.
- **Findings:** grouped by file or ordered by confidence, with a severity filter, anchor-correction notes, status (posted, overflow, skipped), resolutions, Preview and Post, and "Nothing to Post" to close findings without sending. Each finding shows the diff around it with the quoted lines marked, its suggestion as the change it would make, and a confidence badge (high from 0.8, medium from 0.5, else low). Before anything is posted, in every post mode, each finding can be left out, edited or dismissed, and those choices survive quitting. Dismissing means it isn't raised again on that pull request (nothing goes to GitHub); it shows as dismissed with an Undo, lapses when its quoted code changes, and is passed to later reviews. "Nothing to Post" can dismiss everything in the run. A finding can be opened on GitHub at its line (new-side findings only) and, while the worktree exists, in an editor. j and k move between findings, x includes or excludes, e edits, d dismisses.
- **Threads:** all tracked threads, laid out to be read as a discussion, and Fix Feedback while any feedback is open. Each thread is a card: its file and line, origin (PR Patrol, the user, mention) and whether it is outdated across the top, with its state at the top right, a green Resolved badge once it is resolved. Under that, every post in full, the replies set under the first: who wrote it, when, and the text rendered as Markdown under the same limits as a description (no images loaded, HTML as text, only https links open). A resolved thread is folded to its first line until clicked, and the card's top bar folds or unfolds any thread. Reviews with something to say and the conversation comments that count follow, as posts of the same kind, a review with what it came to. An open thread on an open pull request can be replied to or resolved from here; each takes an explicit click, a reply is shown exactly as it will be posted, known secrets are removed from it, and nothing is ever sent automatically.
- **Recovery:** when `findings.json` is invalid, "Ask the Agent to Fix It" shows exactly what will be typed into the live session and types it only on confirmation (a finished session is continued in a terminal first). PR Patrol never types into a session unprompted.

**Keyboard:** ⌘R refresh, ⌘↩ review with defaults, ⌘⇧↩ review with options, J/K move, ⌘T jump to the terminal, ⌘⇧P post findings, ⌘. end session or cancel run.

**Settings:** General, GitHub, Tools (paths, defaults, model lists, permissions, a test session), Repositories, Notifications, Storage (root, disk use, retention, clean up worktrees now).

## 12. Security

- The GitHub token lives only in the Keychain or comes from `gh` at run time; never in configuration, logs, prompts, the agent's environment or run artifacts. Token patterns are removed from logs and transcripts.
- Pull request content is untrusted, and agents have full shell access by design: a pull request that injects instructions can run commands as the user and reach what their shell can reach (the `gh` login, SSH keys, cloud CLIs). Environment scrubbing and denied commands reduce casual misuse but aren't a boundary. The README says so plainly.
- One permissions setting covers every tool, whichever harness runs, and a repository can replace any part of it; a harness can't, since harnesses can be pasted or imported. Standard mode lets every command but the denied ones run without asking; allow-all also opens every folder and website, which only changes Copilot; restricted lets only listed commands run, besides PR Patrol's own files. Extra folders are given to every tool, and listed websites to the tools that ask about them. The settings say what allow-all exposes.
- A session on the branch (fix, rebase or blank) lifts the `git push` deny rule, and no other, so its agent can push to the pull request's branch with the user's own git credentials. Feedback is untrusted like the rest of the pull request, and an agent that follows injected instructions can push them. The agent is told the exact push commands, built only from names checked to be safe in a command.
- Worktrees accept only base-branch instruction files, so a pull request can't configure its reviewer. This doesn't stop injection through pull request content, instruction files that import pull request files, or the user's own hooks; the README says so.
- The normal path never needs the agent to reach GitHub: everything it reads is in the context files, and only PR Patrol writes to GitHub, only validated payloads, with a preview available.
- Pull-request-derived strings are never interpolated into shell commands, and harness, configuration and worktree paths are checked to stay inside the root. Anything the agent or a pull request writes is size-checked before it is read.

## 13. Quality bar

- Behaviour with a decision in it is covered by tests in the core library: configuration precedence, eligibility, event diffing (including rebase versus real change and mentions), diff-to-position mapping, anchor correction, fingerprints, findings validation and fallback, comment rendering, adapter arguments per agent and mode, host and identity handling, instruction-file replacement and symlink containment, duplicate and dismissed matching, and that no code path commits or pushes.
- Integration tests use a fake agent and a mock GitHub client that records reviews, replies and resolves. A gated live suite writes only to a private throwaway repository whose name ends in `-sandbox`.
- Reports on any piece of work say what was verified by running the app and what was only compiled or tested.

## 14. Decisions

- Bundle ID `dev.prpatrol.PRPatrol`; a "PRPatrol Dev" certificate with an ad-hoc fallback.
- Default post mode is `comment`, including on the user's own pull requests.
- GitHub Enterprise Server is supported alongside github.com, built against mocks and documentation until verified on a work machine.
- The user's own pull requests are first-class.
- Sessions on the branch are started only by the user and always attended. A fix session grills the user before any code changes; fixes are folded into the user's own commits and committed on top of anyone else's. A rebase session, opened when PR Patrol couldn't rebase with git alone, rebases and pushes on the click that started it, and stops for the user on anything else. A blank session does what the user tells it.
- Claude Code, Cursor, Copilot and Grok Build are all supported, each as its own choice; Cursor is the default.
- Live write testing uses a private sandbox repository.
- The shipped review harness is a generic example.
- The "review requested from me" badge is not built.
- Grok Build trust, hardening and sandboxing are per-repository opt-ins, off by default.

## 15. Not built

Reply assist (a session that drafts replies), and replying to or resolving threads after a fix session; continuing an ended session on the branch; an editable prompt for one; passing the inter-diff since the last review to harnesses; a CI gate; automatic review of new pull requests; repository context injection; harness comparison and metrics; a URL scheme, CLI and global hotkey; running sessions under a dedicated macOS user or a sandbox profile so a compromised session can't reach the user's credentials.
