# PR Patrol

A macOS app for running AI reviews of GitHub pull requests. It watches repositories for pull requests that are ready for review, runs Claude Code, the Cursor CLI, Grok Build, or the GitHub Copilot CLI on one in an isolated git worktree, and posts the findings as inline review comments. On a re-review it replies to and resolves its own findings that have been fixed. It also tracks replies, resolutions, and mentions, including all feedback on your own pull requests.

Each full review also writes a **Change Brief**: the description's claims checked against the code, a reading map of the change, the places that need your judgement, questions for the author, and sometimes a proposed split into a stack.

A review never approves, requests changes, labels, commits, or pushes. PR Patrol itself changes a pull request only on a click of yours: Approve, Rebase, and Create in a Split into Stack sheet.

`SPEC.md` is the specification. Read [Security](#security) before pointing it at a repository.

## Status

| Part | State |
|---|---|
| github.com, `gh` authentication | Exercised against a private test repository, including posting, re-review, and resolving |
| Claude Code | Verified against 2.1.337 with real sessions, including a full headless review of a sandbox pull request |
| Cursor CLI (`cursor-agent`) | Headless reviews verified against 2026.12.04 (free plan, model `auto`), including denied commands. Interactive sessions and resume not yet tried |
| Copilot CLI | Headless reviews verified against 1.0.121–1.0.122, including denied commands. Interactive sessions and resume not yet tried |
| Grok Build (`grok`) | **Unverified.** Built from documentation, and found and asked for its models on 2.0.13. Three headless runs on 2026-12-17 held a deny rule, but `--permission-mode dontAsk` did not refuse commands that no allow rule covers, and the account's usage limit stopped the rest. A separate tool from Cursor: PR Patrol tells the two CLIs apart by version. See [`docs/agent-cli-notes.md`](docs/agent-cli-notes.md) |
| GitHub Enterprise Server | **Unverified.** Tested against mocks only |
| Keychain token authentication | Not exercised against a live host |
| The app's screens added in the improvements round (briefing, findings checking, Your move, after-a-push, recovery, batches, instruction switches) | Compiled and covered through the logic they call; **not driven by hand in the running app** (the app does launch, on a fresh home, with every migration applied and the shipped harnesses seeded; nothing could be clicked through). Replying to and resolving a thread was exercised against the sandbox repository |
| Change Brief: the brief, its posted sections, split proposals in Ready to Post, Split into Stack and Create Stack | Partly exercised in the app against the sandbox repository with Claude Code; see [Change Brief, as verified](#change-brief-as-verified) |
| Queue Autopilot: the settle clock, candidates, the queue and its put-back after a quit, the gate and held reviews, `auto` permissions and Sandbox commands, Settings, the Autopilot list, a sweep, Take Over | The core is covered by tests with a fake agent and a mock GitHub. `auto` and Sandbox commands were run headless with the real Claude Code 2.1.341, Copilot 1.0.123 to 1.0.124 and Cursor 2026.12.04 in throwaway folders (Grok Build has no `auto` or sandbox here, and was never signed in). `CrashProbe autopilot` killed autopilot with one automatic run going and two waiting, and again once GitHub had taken a review, against the sandbox repository with the fake agent (see [Autopilot after a crash](#autopilot-after-a-crash)). The app launched on a fresh home with autopilot on, applied migration v13 and read the sandbox's pull requests. **No real agent has reviewed a pull request automatically, nothing of someone else's has been reviewed (every sandbox pull request is this account's own), and the new screens, the Autopilot list, the sweep sheet, Take Over and the Settings sections, haven't been driven by hand** |
| Closed-loop rounds: the "For your agent" block, answers to replies (resolve, counter, concede), follow-up runs, the change since your review, answers after a fix session, and their screens | The core is covered by tests with a fake agent and a mock GitHub. GitHub's behaviour was checked live on the sandbox repository first (a reply to a reply, resolving twice, a bot's comment, the body limit; see [`docs/agent-cli-notes.md`](docs/agent-cli-notes.md)). `CrashProbe` then killed a real process (SIGKILL) between a concession's reply and its resolve, in the middle of a Post All, with a follow-up run going, after a fix session ended and before its answers were made, and after a split proposal's comment landed (see [Closed loop after a crash](#closed-loop-after-a-crash)). The app launched on an empty home, applied every migration (v15 included), seeded the shipped harnesses and read the sandbox's ten pull requests. **No real agent has answered a reply or run a follow-up. The author's replies are simulated: the sandbox has one account, so `CrashProbe --other` reads a reply this account wrote as someone else's, in the private home only, and nothing of someone else's has been answered. A kill between a run ending and its answers being made, and one between a resolve and its dismissal, weren't done for real (the first was simulated by deleting the rows; both are covered by tests). The new screens (Ready to Post's editor and Close, the Threads cards, the Findings edit, Settings) haven't been driven by hand** |
| Rebase through GitHub, Review Stack choices, Fix Stack | Compiled, and covered by tests against a local git remote and a mock GitHub that rebases as GitHub's Update with rebase does. **GitHub's `updatePullRequestBranch` mutation hasn't been called against a real host, and the sheets and buttons haven't been driven by hand** |
| Attended reviews, batches in terminals, Review Stack as one session, unrestricted Open Session, kept sessions on the branch | Compiled, and the core covered by tests with a fake agent and a mock GitHub; **not driven by hand in the running app, and no real agent has run a Review Stack session** |
| The render check: each comment read with GitHub's parser before it is posted, and held if it would load an image from a domain that isn't allowed | Covered by tests: 64 inputs, against what GitHub's `POST /markdown` loaded for each on 2026-12-12, and the holds with a mock GitHub. **Not compared with a comment actually posted, and the new warnings haven't been looked at in the running app** |

## Setting up

Requires macOS 26 or later with a matching Xcode, plus Xcode's Metal Toolchain component (about 840 MB, once per machine), which the terminal library needs:

```sh
xcodebuild -downloadComponent MetalToolchain
```

Then:

```sh
make build     # build/PRPatrol.app
make test
make run       # refuses while a PR Patrol is already running: quit it first
make install   # copies the app to ~/Applications
```

You also need `git`, at least one agent CLI that is signed in, and either the GitHub CLI signed in to each host (`gh auth login --hostname <host>`) or a token.

### Signing certificate (optional)

Without a certificate the app is signed ad-hoc, and its identity changes on every build, so macOS may ask for Keychain and notification access again. To avoid that, create a certificate once per machine:

1. Open Keychain Access, then **Keychain Access → Certificate Assistant → Create a Certificate…**
2. Name it `PRPatrol Dev`, with identity type **Self-Signed Root** and certificate type **Code Signing**.
3. Open the new certificate, expand **Trust**, and set **Code Signing** to **Always Trust**.
4. Run `security find-identity -v -p codesigning` and check that `PRPatrol Dev` is listed.

The first build that signs with it asks for access to the key. Choose **Always Allow**; the build waits until you answer.

### First run

1. Start the app. It creates its home at `~/PRPatrol` with a commented `config.yaml` and an example harness, `deep-review`.
2. **Settings → GitHub:** check each host with **Test Connection**.
3. **Settings → Tools:** pick the default tool (Cursor unless you change it), check the detected path and version, and use **Test Session**. Only tools whose CLI is installed can be chosen for a review.
4. **Settings → Repositories**, or **+** beside a host in the sidebar: add `owner/repo` and the label that marks a pull request ready, then use **Check Access**. It reads only, so a token that may not post shows up at the first post.
5. Select a pull request and choose **Review** (⌘↩).

On a new machine, or after a CLI updates, run:

```sh
make verify-agents                      # report in build/verify-agents-report.md
make verify-agents ARGS=cursor          # one agent
make verify-agents ARGS=--no-sessions   # no model calls
```

It records each CLI's version, help text, and models, runs short real sessions in an empty temporary folder, and tries a denied command. The report holds raw CLI output, so check it before sharing it.

To see what a crash does, `CrashProbe` kills a real process at a chosen step (mid-run, or mid-post at one of five points) in a private home, then does what the app does at start and prints what it finds. It writes to GitHub, so it refuses any repository whose name doesn't end in `-sandbox`:

```sh
swift build
P=.build/debug/CrashProbe H=/path/to/scratch/home
$P setup --home $H --repo owner/x-sandbox --agent Tests/Fixtures/fake-agent.sh
$P run  --home $H --pr 3 --fake lingers --die findings   # killed with findings in the worktree and the agent still going
$P report --home $H --pr 3                               # what a fresh start finds, and ends
$P run  --home $H --pr 4 --post-mode triage              # a run whose findings wait
$P post --home $H --run <id> --die after-review          # killed once GitHub has the review
$P report --home $H --pr 4
```

For autopilot, `CrashProbe` has four more commands. The sandbox has no one else's pull requests, and autopilot never reviews the account's own, so `others` marks chosen pull requests as someone else's in the private home only (GitHub isn't told; the next poll undoes it):

```sh
$P autopilot-config --home $H --settle-hours 0.1 --max-concurrent 1
$P others --home $H --pr 7,8,9                          # open sandbox pull requests, labelled ready for review, with nothing posted on them
$P standing --home $H                                   # what waits for its settle time, and for how many more seconds
$P autopilot --home $H --fake lingers --die running     # recover, put back, start what is due; killed with one run going and the rest waiting
$P autopilot --home $H --fake ok --die after-review     # killed once GitHub has taken the first review
```

For Closed-loop (answers to replies, follow-up runs, fix-session answers), `CrashProbe` has three more commands and two options. `--other LOGIN` makes the probe read a reply you wrote yourself on GitHub as written by someone else (in the private home only), because the sandbox has one account:

```sh
$P autopilot-config --home $H --settle-hours 0.001 --reply-settle 0.01    # reply settle time in minutes
$P run --home $H --pr 8 --fake answer-concede --other ana-reviewer         # a review that answers the reply; the answer is held
$P held --home $H                                                          # every held item, with what a post of it has done so far
$P post-held --home $H --id 1 --die after-reply --other ana-reviewer       # killed once GitHub has the reply (or after-resolve, after-comment)
$P fix-session --home $H --pr 7 --die before-sweep --other ana-reviewer    # a fix session ended with answers.json, killed before its answers were made
$P report --home $H --pr 7 --other ana-reviewer                           # a fresh start: recovers held posts, makes the answers that were never made
```

To try the app without touching `~/PRPatrol`:

```sh
open build/PRPatrol.app --args -prpatrolHome /path/to/scratch/home
```

A copy on another home names it in its window's subtitle and at the top of its menu-bar menu.

## Using it

- **Every review you start runs in a terminal** inside the app, where you can steer the agent: Review, Review Again, Re-check, Retry, Run Options, a batch and Review Stack alike, whatever `review.mode` or a harness says. When it writes its findings you get a banner with **Preview** and **Post**. Nothing is posted until you press Post, unless `review.interactivePost` is `auto`.
- **Headless** reviews are for reviews PR Patrol starts on its own (`review.mode`, a harness's `mode` and a repository's `mode` are for those only). They run in the background and post according to the post mode when they finish. **Continue in Terminal** reopens one.
- **Autopilot** (Settings → Repositories, per repository; defaults in Settings → General) reviews other people's open pull requests in the background once their content has been unchanged for the settle time, and posts what it finds as you would, unless the gate holds it in Ready to Post. A pull request reviewed before, then changed and settled, gets a re-check of the earlier findings, only while it has open PR Patrol threads; the new code waits for you. The **Autopilot** entry under Activity shows what is reviewing now (with Show, **Take Over**, which stops the background review and continues the same conversation in a terminal, and Cancel), what waits for a place, and what is up next with a countdown. **Review N unreviewed** (Your Move's toolbar, the menu bar item, the notification after an unlock) runs the same reviews now for every unreviewed pull request, in every watched repository, ignoring the settle time and the daily limit. Your Move sorts by risk; its rows say what autopilot did ("Autopilot posted 3 high", "3 high ready to post", "Updated since your review · re-check: 2 fixed, 1 still present"). Automatic reviews never run with looser permissions than one you start; see `autopilot.permissions`.
- **Checking findings:** each one shows the diff lines it is about, its confidence, and what its suggestion would change. Before posting you can leave findings out, edit them, or dismiss them so they aren't raised again on that pull request; the next review is told about dismissals.
- **Post modes:** `comment` posts a review straight away; `pending` creates a review only you can see, to submit on GitHub (replies to fixed threads wait for you); `triage` posts nothing until you pick findings and press **Post Selected**.
- **Preview Payload** shows the exact JSON that Post will send.
- A pull request counts as **reviewed** once its findings are posted (or held in a pending review), or you press **Nothing to Post**, or a run comes back with no findings and nothing to resolve. Until then it reads "Findings ready", whatever a later run did.
- If the findings don't all fit in one review, it says how many were left out; post again to send them.
- **After a push:** a pull request updated since your review lists the files changed since the commit you reviewed (kept even through a force-push), links GitHub's comparison, and says for each open thread of yours whether its quoted code changed. **Re-check Earlier Findings** runs a short review that only says whether those were fixed.
- **Threads:** the Threads tab reads like a discussion: each review thread is a card with every post in full, replies under the first, rendered as Markdown. A resolved thread carries a green **Resolved** badge at its top right and is folded to one line until you click it. An open thread can be replied to or resolved from there; Resolve takes one click, with no confirmation. A reply is shown exactly as it will be posted and only goes after you press Send; known secrets are removed from it.
- **Fix Feedback** (Overview, Threads, or an idle Terminal tab) opens a terminal session on the pull request's open feedback: every unresolved review thread and every review with a body, from PR Patrol or anyone else. The agent opens by grilling you, one question at a time with its recommended answer, until it is clear what to fix and how. Then it fixes on the pull request's own branch. A fix to code from one of your commits is folded into that commit (`--fixup` and an autosquash rebase); a fix to anyone else's code is committed on top. It asks before rewriting someone else's commit, and it pushes once you agree, with a lease when history was rewritten. Which commits are yours comes from GitHub. The session works in a **branch worktree** of its own, which reviews and cleanup leave alone while it holds anything not committed or pushed; Overview shows it, with **Discard**. A fix session isn't a review: it doesn't post, reply or resolve threads, and doesn't count as reviewing the pull request. **Re-check Earlier Findings** afterwards resolves PR Patrol's own fixed threads.
- **Change Brief:** every full review also writes `brief.json` first (Run Options' **Change Brief** switch turns it off for a run, a harness's `brief: false` for every run of it, and Re-check never writes one). Overview opens with the **Brief**: the description's and commits' claims checked against the code, not found and partial first; the change in reading order, each group expanding into the diff lines it covers, with anything the map left out listed as "Not in the agent's map"; "verify yourself" places, which Approve's tooltip names until you have opened them; questions for the author; and a proposed split. A brief written for an earlier version of the pull request says so. A list row says "2 claims not found · split proposed". The brief is the agent's reading of an untrusted pull request: the review still covers the whole diff.
- **What a review posts from the brief:** on someone else's pull request, claims not found or only partly found go in the review body under "Description vs. code", with where they were claimed and what the agent found, and the brief's questions under "Questions for the author". Each is posted once per pull request, and new ones alone make a review. The Findings tab lists them under **From the brief**, each with a switch to leave it out. Nothing from the brief is posted on your own pull requests.
- **Ready to Post**, under Your Move in the sidebar, lists what waits for your click before it goes to GitHub, with why. **Post** shows the text exactly as it will be posted first; **Post All** posts every item whose pull request hasn't changed since and leaves the rest, saying why. It holds split proposals, and reviews that autopilot or a sweep would have posted but didn't (the gate, the confidence floor, a branch that moved, your pending review, a failed post, something that would load from a domain you haven't allowed), with the reason and when it is next tried.
- **Split proposals:** when the brief of someone else's pull request proposes a split, a conversation comment headed "Suggested split into a stack" waits in Ready to Post: the reason, the parts, and a folded instruction for the author's agent. It always waits for your click. A later review replaces it, and one whose brief proposes no split closes it.
- **For your agent:** every review posted on someone else's pull request that leaves something open ends with a folded block holding a brief for the author to paste into their own agent: an item for each finding posted and each earlier PR Patrol thread still open, with its link, place, recommendation and how to confirm the fix, and a request to reply on each thread with the commit that fixes it. It is built from the findings, with no agent call, and left out when the body has no room for it.
- **Answers to replies:** when someone other than you (and not a bot) replies to a PR Patrol thread on someone else's pull request, a review that checks the thread answers in one of three ways. **Resolve** (the code shows the fix) replies "Fixed in …" and resolves, with the run's other replies. **Counter** (the reply doesn't hold) and **Concede** (the author is right: it replies, resolves the thread and dismisses the finding, with the reason "Conceded: …") argue with a person under your name, so each waits in Ready to Post for your click, whatever the gate or the mode. Every answer can be edited first; an edit is kept beside the draft. A thread that has had `review.talkToAuthorAfter` rounds (2 by default; a round is a run of comments by others followed by one from you) gets no more drafts: its row says "Talk to the author", and the pull request is in Your Move once the other side has had the last word. Posting an answer writes what it will do (reply, resolve, dismiss) before sending anything and reads the thread back first, so none is sent twice.
- **Follow-up runs:** with autopilot on, replies that have been quiet for `autopilot.replySettleMinutes` (30) start a run like an automatic re-check, which counts against the daily limit and doesn't mark the pull request reviewed. The Autopilot list says when it will start. A push that has settled brings the replies into the re-check it starts anyway. Bots' comments never start one.
- **After a fix session:** the agent in Fix Feedback or Fix Stack is told to write `.prpatrol/answers.json` as it goes: for each thread it dealt with, fixed (with the commit) or declined (with the reason). When the session ends, PR Patrol checks that a fixed commit is on GitHub and holds one answer per thread in Ready to Post: "Fixed in …" (which also resolves the thread when it is PR Patrol's or yours), or, for one the agent declined, a reply that keeps the thread open. A session that was cut short is swept at the next start; the answers are made once. Nothing is posted until you click.
- **Split into Stack** (in the Brief of your own pull request, when its brief proposes a split; ⌥-click for Run Options) opens a session that grills you about the split, one question at a time, then rebuilds your branch as part 1 and each further part as a new branch on the one below, named `<your branch>-part-2`, `-part-3` and so on. It checks that nothing was lost, and pushes once you agree, each push with a lease. The button says why when it can't start: a branch in a fork, a pull request stacked on yours, an open session, or a part's branch name already taken on GitHub. When the session ends, PR Patrol checks the branches on GitHub, and the **Create Stack** sheet shows the pull requests it would open and your pull request's new title and description, all editable, with any warnings (which make Create take a second click). **Create** opens them from the bottom up, each saying which part of the stack it is, then updates yours with the list of the new ones. If GitHub refuses one, it stops and says so, and **Retry** carries on. Nothing is closed or deleted, and no labels are added. Until everything is created, the Brief offers **Create Stack…** to open the sheet again.
- **Ready to Approve**, below All Eligible in the sidebar, lists other people's open pull requests that you have reviewed at least once and that have nothing left open: every review thread is resolved, whoever started it, no findings of yours wait to be posted, and you haven't approved it yet. The list's help button says exactly what counts.
- **Approve** (Overview, or a row's menu) approves a pull request on GitHub as you, by running `gh pr review --approve`. It takes one click, with no confirmation; its tooltip says what is still open on the pull request, if anything. No agent is involved. It needs the [gh CLI](https://cli.github.com), signed in to the host. A pull request you have approved carries a green **Approved** mark in its list row and in Overview; so does one of your own once its reviewers have approved it.
- **Stacks:** see [Stacked pull requests](#stacked-pull-requests) for how reviews and rebases treat them. Pull requests that build on one another, each one's base branch being the branch of the one below it, are kept together in every list: the bottom one first, the ones stacked on it set in under it, wherever the first of them would have sorted, with a gap above each pull request or stack and none between a stack's members. A row says which pull request it is on ("on #21") or how big the stack under it is, and Overview has a **Stack** section listing the whole stack from the branch it rests on, each other member a link to it. Only the members a list would show anyway are in it. A stack is found among open pull requests of one repository, on branches in that repository; a fork's branch of the same name doesn't count.
- **In progress:** while a review is running in the background, or a session is open on a pull request, its status chip carries a moving progress icon, in the list, in Overview and in a stack. It stays still when Reduce Motion is on.
- **Behind the base:** a list row shows how many commits the base branch has that the pull request's branch lacks, or a red **Conflicts** badge when bringing them in would conflict. Overview says which files would conflict. Each poll checks the pull requests that are eligible for review; a session on any other pull request still works out where its branch stands when it opens.
- **Rebase** (Overview, an idle Terminal tab, or a row's menu) brings the pull request's branch up to date in one click. PR Patrol asks GitHub to rebase it onto its base branch, as the **Update branch → Update with rebase** button on the pull request page does, with the head it just fetched as a lease, so a branch that moved meanwhile is left alone. No agent is involved and PR Patrol pushes nothing itself, so approvals stay wherever GitHub's own rules keep them across an update of the branch. In a stack, the pull requests stacked on it are then rebased too (below). If GitHub refuses (a conflict, mostly), or the branch worktree holds work that isn't on GitHub, nothing is changed and a session opens in which the agent rebases it with you and pushes it. That push is an ordinary push, so the repository's rules may dismiss approvals for it. A notice says which happened. ⌥-click goes straight to the session. It is disabled when the branch already has everything on its base.
- **Open Session** (Overview, an idle Terminal tab, or a row's menu) is the escape hatch: it opens the agent on the pull request's branch with no task and no restrictions, for you to direct. Every permission is granted, no command is denied, Copilot keeps its built-in servers and a repository's Grok hardening and sandbox aren't applied. It works in the same branch worktree as Fix Feedback and Rebase. It is told where it is (the base branch as fetched, how far behind the branch is and where it would conflict, and the exact push commands, with the lease filled in) and given no rules, and waits for you. PR Patrol's own GitHub token is kept out of its environment; your own `gh` and git credentials work as in your shell.
- **Sessions on the branch are kept:** Open Session, Fix Feedback, Fix Stack, rebase and Split into Stack sessions are listed in the Runs tab under **Sessions on the branch**. One still running when PR Patrol quit or crashed is marked interrupted and listed under **Interrupted** in Sessions. If it had pushed to a branch with pull requests stacked on it, PR Patrol offers to rebase them (it never does so on its own). The newest on a pull request can be continued with **Continue in Terminal** (Runs, the idle Terminal tab, or Interrupted), in the same worktree and conversation, except for Cursor, which gives no session id to continue by. ⌥-click it, Rebase, or Fix Feedback, to choose the tool and model first.
- **Instruction files:** the expanded briefing in Run Options has a switch per inherited instruction file. Switching one off leaves it out of that run's worktree (retrying or continuing the run keeps it off). A switch can only leave a base-branch file out; the pull request's own copy never reaches the agent either way. Leaving out a file also leaves out any guardrails in it.
- **Batches:** select several pull requests and choose **Review N Selected**. Each opens in a terminal of its own, `review.maxConcurrent` at a time; the rest are listed under Sessions as waiting for a terminal, where each can be cancelled. If you quit, they are kept and come back paused under Sessions, where you can **Resume** or **Discard** them; none opens a terminal by itself. By default they hold their findings for you to pick.
- **When something goes wrong:** the Runs tab shows the end of a run's error output and transcript, **Retry with…** opens Run Options filled in from the run, and for unusable findings **Ask the Agent to Fix It** shows what it will type into the session and sends it only when you confirm. A banner appears if the pull request is pushed to during a review, and Overview warns when you already have a pending review.
- **Retry** and **Start a Fresh Session** reuse the earlier run's agent, mode, post mode, and overrides.
### Change Brief, as verified

Run in the app (on a scratch home) against the sandbox repository with Claude Code 2.1.339, on 2026-12-08:

- **Exercised:** a headless review of a 270-line pull request whose description claims two things the code doesn't do wrote a valid brief that found both "not found" and a third claim partial. Overview showed the Brief in order, the list row read "2 claims not found", and the Findings tab offered nothing from the brief on the account's own pull request. With the shipped harness the agent judged the pull request not worth splitting; a harness stating a one-concern-per-pull-request rule got a split proposed. **Split into Stack** then ran its session: the agent asked about the split, rebuilt the branch as two parts, checked that nothing was lost, ran each part's tests, wrote `split.json` and pushed both branches with leases. Ending the session opened the **Create Stack** sheet; **Create** opened the second pull request on the first and updated the original's title and description, and the next poll showed the stack. The Brief then said "changed since", and Split into Stack was disabled with its reason.
- **Not exercised in the app:** posting the brief's mismatches and questions, and split proposals in Ready to Post, which apply only to other people's pull requests (every sandbox pull request is this account's own); Create's warnings and second click, a failure and **Retry**, and **Create Stack…** after the sheet is closed (covered by tests against a mock GitHub and a local git remote); marking a verify-yourself item looked at; briefs from Cursor, Copilot or Grok Build.
- Before an interactive Claude Code session in a new folder, Claude Code asks whether to trust it, and, until it has been accepted once, whether to accept Bypass Permissions mode. Both default to "No, exit", and PR Patrol answers neither. See [`docs/agent-cli-notes.md`](docs/agent-cli-notes.md).

- You aren't notified of your own merging or closing, or of changes pushed to your own pull requests (including a teammate's push).
- PR Patrol stops rather than posting if you already have a pending review on the pull request, and asks first if the head has moved since the review.
- ⌥-click **Review** for Run Options, which shows where each prefilled value came from.

| Shortcut | Action |
|---|---|
| ⌘R | Refresh |
| ⌘↩ / ⌘⇧↩ | Review the selected pull request / with options |
| J / K | Next / previous pull request, when the list has focus (marks it seen after a moment) |
| ⌘J | Next pull request with unseen activity |
| ⌘O | Open the selected pull request on GitHub |
| ⌘1–⌘5 | Overview, Terminal, Findings, Threads, Runs |
| ⌘T | Jump to the terminal |
| ⌘⇧P | Post findings, if they are on screen; otherwise show them |
| ⌘. | End the session or cancel the run |

Polling stops while the screen is locked, the session is inactive, or the Mac is asleep. Sessions already running keep going.

### Autopilot after a crash

Run on 2026-12-10 against `NeverOddOrEven/pr-patrol-sandbox` with the fake agent, a settle time of 0.1 h and one review at a time, on three new pull requests (#7 to #9):

- **The settle clock:** `standing` in two separate processes counted down the same time from the pull requests' `contentChangedAt` (353 s, then 347 s six seconds later), so it is read back from the database, not restarted.
- **Killed with one running and two waiting:** autopilot started #9, #8 and #7 oldest first. Killed with #9 running and its findings written, a fresh start found #9 interrupted with its findings kept, and #8 and #7, which had never started, interrupted too. Nothing was on GitHub.
- **Started again:** #8 and #7 came back in their original order, then #9 as a new attempt (one cut-short attempt is under the limit of two).
- **Killed once GitHub had the first review:** #8 has exactly one review (the one GitHub took); the next start recorded it ("They had reached GitHub, and are recorded now") and sent nothing more. #9, put back and finished, posted once. #7's findings had arrived but its post hadn't begun, so they stay under **Findings waiting** for a click; nothing posts them at the next start.

### Closed loop after a crash

Run on 2026-12-10 against `NeverOddOrEven/pr-patrol-sandbox` with the fake agent, on pull requests #7 to #9, each kill a real SIGKILL followed by a fresh process on the same home. A person's reply was a comment this account wrote on GitHub, read as `ana-reviewer`'s by `--other`:

- **A concession killed between its reply and its resolve:** GitHub held one reply and the thread was open. A fresh start said "Replied; not resolved yet, not dismissed yet. Post finishes it." and sent nothing. One Post resolved the thread and wrote the dismissal ("Conceded: …"); GitHub still held one reply. A fix session's answer killed at the same point behaved the same way.
- **Post All killed during its second reply:** the first answer had posted and GitHub held its one reply. The second said "Replied, dismissed; not resolved yet" (the finding was already dismissed by the earlier concession, so the read-back counted that step as done). The next Post All sent no reply, resolved the thread, and posted one.
- **A follow-up run killed while it ran:** the run was `interrupted`, and the agent it left behind was ended at the next start ("agents an earlier process left running, now ended: 1"). The pull request was due again, the reply wasn't counted as answered, and the next follow-up answered it.
- **A fix session killed after it ended, before its answers were made:** nothing was held. The first start made the one answer and the second made none. One killed while still running was marked interrupted at the next start, and its answer was made the same way.
- **A split proposal killed once its comment landed:** GitHub held one comment and the item still waited. Post sent nothing more and settled it.
- **Simulated, not killed:** the drafts of a follow-up run that ended and whose answers hadn't been made were removed from the database. The first start made them, once, and the second made none.
- **Found by that run, and fixed:** a start made a fix session's answer again after a newer run's answer had superseded it, and it then superseded the newer one. An answer that says what a superseded one said isn't made again, and a counter or concession from a run that began after a session's answer now takes its place.
- **Not run:** a kill between a resolve and its dismissal, which the tests cover with a client that fails there, and answers from a second account.

### Stacked pull requests

Authors often split work across a stack on purpose, leaving something in one pull request for a later one to finish. A review that only sees one of them flags what the next one fixes. So a review of a stacked pull request is told about the stack (on by default; `stackAware: false` turns it off for a repository, and Run Options has a switch for one run):

- **What it sees:** `.prpatrol/context/stack.json` lists the stack's members below and above it. For each one above, it gets that pull request's own diff and the diff from this head to the top of the stack. It reviews its own diff as usual, but checks each finding against the pull requests above it, in the code rather than their descriptions.
- **What is posted:** a finding that a pull request above deals with is still posted, rated as if this one merged alone. Critical, high and medium go inline with a note: "↗ Fixed later in the stack, in #14. … This matters only if this pull request merges without #14." The note names any other branch of the stack that doesn't have the fix. Low and nit go into a folded **Addressed later in the stack** section of the review body. The Findings tab marks them **later in stack (#14)**. If the review names a pull request that isn't above this one, the finding is posted as an ordinary one and the Findings tab says why.
- **Earlier threads:** when one of PR Patrol's open threads is fixed by a pull request above rather than by this one, PR Patrol replies "↗ Addressed in #14, which is stacked on this" and leaves the thread open. It says so once for each pull request.
- **Ready to Approve** doesn't count an open thread whose fix waits higher in the stack, unless the finding is critical or high. Approve's tooltip still names those threads.
- **If the fix goes away:** PR Patrol watches the pull request that holds each fix. If it closes without merging, or a push changes what it does to the file (a rebase alone doesn't count), the lower pull request moves to Your Move with "The fix in #14 may be gone". A notification goes out too (`notifications.events.stackFixLost`, on by default), and Overview offers **Re-check Earlier Findings** and **Review Again**. Once the fix merges, or the thread is resolved, PR Patrol stops watching it.
- **Review Stack** (Overview's Stack section, or a stack member's row menu) reviews the members you choose in one terminal session, from the bottom up. Every open, eligible member is listed with a switch, on to start with except for those already approved, which are marked **Approved** and start off. The members it can't review are listed, with why. Each member is prepared as its own review would be and keeps its own run, findings and brief, posted to its own pull request; the session runs in the lowest member's worktree, and the others' Terminal tabs point to it. Ending, cancelling or continuing it acts on every member.
- **Fix Stack** (beside Review Stack) opens one terminal session that fixes the open feedback across the stack. Every open member is listed with a switch, on for those with open feedback; turn one on without feedback when a fix belongs in it. Each chosen pull request gets its own branch worktree, as Fix Feedback prepares it, plus the stack context a review gets. The session runs in the lowest one's worktree and may work in the others, whose Terminal tabs point to it. The agent reads every chosen pull request's feedback and checks, in the code and not in descriptions or commit messages, whether a pull request higher in the stack already deals with each item; it tells you so instead of fixing it twice. It grills you once across the stack, including which pull request each fix belongs in. For a pull request with others stacked on it, it asks whether to fold fixes into your commits, which rewrites the branch so GitHub can't carry the ones above over cleanly, or to commit them on top. Then it fixes from the bottom up, each pull request in its own worktree, and pushes each once you agree. It doesn't rebase the branches above onto the fixes: when the session ends, PR Patrol has GitHub rebase the pull requests stacked on each one that moved, as Rebase does.
- **Rebasing a stack:** once **Rebase** has rebased a pull request, GitHub rebases each one stacked on it the same way, parent first, so rebasing the bottom of a stack rebases all of it. One already built on the new head is left alone. GitHub's rebase replays every commit the branch has that its base lacks, not only the pull request's own, so PR Patrol compares each one's change and commit count with what they were, and the notice says to check one where either differs. One GitHub refuses (or with unpushed work in its branch worktree) goes to a rebase session, which takes along only its own commits (`git rebase --onto <new head below> <old head below>`); everything stacked on it, or on one with a session open, is left as it was. When a rebase or Fix Stack session ends, the pull requests stacked on each one it pushed are rebased the same way, from the heads they were built on when it started. The notice says what happened to each.

## Configuration

Settings live in `config.yaml` in the PR Patrol home. Changes are picked up while the app runs; saving from the app rewrites the file and drops comments. Unknown keys and invalid values are reported as errors, and the app keeps using the last valid settings.

| Key | Default | Meaning |
|---|---|---|
| `pollIntervalMinutes` | `15` | How often to poll |
| `power.preventIdleSleep` | `whileReviewing` | `whileReviewing` (any active session), `whileRunning` (app open), or `never`. The display may still sleep |
| `notifications.dockBadge` / `dockBounce` | `true` / `false` | Badge the Dock icon / bounce on news |
| `notifications.dockBadgeCounts` | `yourMove` | What the badge counts: `yourMove` (pull requests that need you) or `unseen` (the old behaviour) |
| `notifications.systemNotifications` | `false` | Master switch for pop-ups |
| `notifications.menuBarExtra` | `false` | Menu bar item |
| `notifications.events.*` | on, except `findingsReady` | `newPR`, `prUpdated`, `threadReply`, `threadResolved`, `mentioned`, `reviewFinished`, `reviewFailed`, `findingsReady`, `stackFixLost` (a fix a finding was posted as waiting for, higher in the stack, may be gone), and, for your own pull requests, `reviewSubmitted` and `newFeedback`, which follow `threadReply` until you set them, and `autopilotPosted` and `autopilotHeld` (autopilot or a sweep posted a review, or one waits in Ready to Post; several at once are one notification) |
| `github.hosts[]` | github.com | `host`, and `auth`: `ghCLI` or `keychainToken` |
| `ownPRs.enabled` | `true` | Include your own pull requests |
| `ownPRs.requireLabel` / `includeDrafts` | `false` / `true` | Gates for your own |
| `ownPRs.trackAllFeedback` | `true` | Track every reviewer thread and review on them |
| `agents.default` | `cursor` | `cursor`, `claude`, `copilot`, or `grok` |
| `agents.<agent>.binary` | `auto` | Or a full path |
| `agents.<agent>.orchestrator` | effort `high`, context `default` | `model`, `effort`, `context`. No `model` sends the tool's own `default` (Claude Code, Grok Build) or `auto` (Copilot, Cursor), so your personal CLI settings never choose; Run Options says when a model isn't pinned. Effort is always sent: `default` is refused wherever leaving it out would let your CLI settings decide |
| `agents.<agent>.extraArgs` | `[]` | Appended to every launch |
| `agents.<agent>.timeoutMinutes` | `60` | Headless runs only |
| `agents.cursor.modelSlugs[]` | `[]` | `{ model, effort, context, slug }`, since Cursor encodes effort and context in the model name. Not needed where `cursor-agent` lists `<model>-<effort>` itself |
| `agents.<agent>.modelEfforts[]` | `[]` | `{ model, efforts }`: the effort levels a model takes, for a model PR Patrol's built-in list doesn't know or has wrong. `*` in `model` matches any run of characters, and `default` is the model the CLI picks. Read before the built-in list |
| `agents.permissions.mode` | `standard` | What every tool may do without asking. `auto`: the tool's own classifier decides what runs and a headless run asks nothing (Claude Code `--permission-mode auto`, Copilot `--assisted-approval`, Cursor `--auto-review` with Sandbox commands, otherwise the same as `standard`; Grok Build has none and runs as `standard`). `standard`: every command but the denied ones. `allowAll`: also every folder and website, which only changes Copilot. `restricted`: only `allowedCommands`, plus writing PR Patrol's own files and `mv`; a terminal session asks about the rest and a headless run refuses it (not yet tried in real sessions) |
| `agents.permissions.sandbox` | `false` | Sandbox commands: the agent's shell commands run in the tool's own OS sandbox where PR Patrol has checked it. Claude Code blocks the network too; Copilot's sandbox protects the filesystem only; Cursor takes it only with `auto`, and then blocks the network; Grok Build has none and runs unsandboxed. Settings say which applies |
| `agents.permissions.directories` | `[]` | Folders outside the worktree the agent may use (absolute or `~/`), passed as `--add-dir` to every tool |
| `agents.permissions.urls` | `[]` | Sites Copilot may fetch without asking, and in restricted mode Claude Code too |
| `agents.permissions.allowedCommands` | `git diff, git log, git show, git blame, rg, ls` | The commands restricted mode lets run |
| `agents.permissions.deniedCommands` | `gh, curl, wget, git push` | Passed to each CLI as deny rules, in every mode. A file that still has `agents.deniedCommands` is read as this |
| `review.mode` | `interactive` | Or `headless`. Only for reviews PR Patrol starts on its own: every review you start runs in a terminal. Autopilot's and a sweep's are always headless |
| `review.maxConcurrent` | `2` | Limit on headless runs and on a batch's terminals; a single review you start only warns |
| `review.postMode` | `comment` | `comment`, `pending`, or `triage` |
| `review.defaultHarness` | `deep-review` | The harness Review uses where a repository doesn't choose its own; starred under **Review Harnesses** |
| `review.editorApp` | unset | An application (a name such as `Zed`, or a path to a `.app`) that Open in Editor uses; the system's plain-text editor when unset, never the file's own handler |
| `review.interactivePost` | `confirm` | Or `auto` |
| `review.minSeverity` | `low` | Findings below it go in the review body |
| `review.maxInlineComments` | `30` | The rest go in the review body |
| `review.attributionFooter` | `true` | The "AI-assisted review" line |
| `review.resolveFixed` | `true` | Reply to and resolve fixed findings |
| `review.allowMentions` | `true` | Whether an `@mention` the agent wrote notifies whoever it names. `false` posts it so it reads the same and notifies nobody |
| `review.imageDomains` | `[]` | Domains an image the agent wrote may load from, such as `example.com`, subdomains included. An image from anywhere else is posted as its alt text, and the preview names its domain. A post that would still load one is held in Ready to Post instead of going out on its own |
| `review.talkToAuthorAfter` | `2` | Rounds of replies on a thread after which PR Patrol stops drafting answers and says "Talk to the author" |
| `autopilot.settleHours` | `4` | How long a pull request's content (its diff, so a rebase doesn't count) must stay unchanged before autopilot reviews it |
| `autopilot.replySettleMinutes` | `30` | How long replies to PR Patrol's threads must have been quiet before autopilot starts a follow-up run to answer them |
| `autopilot.dailyLimit` | none | The most automatic reviews started in a local calendar day, counted from the runs themselves |
| `autopilot.gate` | `false` | Hold what autopilot finds in Ready to Post for a click instead of posting it |
| `autopilot.confidenceFloor` | none | Findings that state a confidence below this wait in Ready to Post and the rest post; findings that state none post |
| `autopilot.permissions` | `mode: auto`, `sandbox: false` | What automatic reviews ask for. Never looser than a review you start in the same repository: of the two, the tighter applies, and Settings (General, and each repository) say which held it back and where the mode came from |
| `storage.runRetentionDays` | `90` | How long run history is kept after a pull request closes |

Each entry in `repositories`:

| Key | Default | Meaning |
|---|---|---|
| `name`, `host` | —, `github.com` | `owner/repo`; the host must be listed under `github.hosts` |
| `enabled` | `true` | |
| `requiredLabels`, `labelMatch` | `["ready for review"]`, `all` | `all` or `any` |
| `excludedLabels`, `skipAuthors` | `[]` | |
| `muted` | `false` | Stays listed, with no badge and no notification |
| `stackAware` | `true` | A review of a stacked pull request is shown the pull requests above it, and a finding one of them fixes is posted as fixed later in the stack (see [Stacked pull requests](#stacked-pull-requests)) |
| `instructionExcludes` | `[]` | Base-branch instruction files never given to the agent, e.g. `docs/AGENTS.md` or `CLAUDE.local.md` (a pattern with no `/` matches at any depth, ignoring case) |
| `grok` | all off | Grok Build only. `trust: true` passes `--trust` so the base branch's `AGENTS.md` is read, and records a trust grant for each review's folder; without it a headless Grok review may ignore your instruction files. `hardened: true` adds `--no-memory` and denies reads of `.grok/auth.json`. `sandbox: strict` (or `workspace`, `read-only`) adds `--sandbox`; `strict` may stop git working inside the review. None of these has been run against a real review: try them on a throwaway repository first |
| `talkToAuthorAfter` | not set | This repository's own value of `review.talkToAuthorAfter` |
| `skipDrafts` | `true` | |
| `defaultHarness`, `harnesses` | not set, `[]` | `defaultHarness` is this repository's own harness for Review; not set, it follows `review.defaultHarness`. `harnesses` is an allow-list; empty allows all |
| `agentOverrides` | `{}` | `agent`, `orchestrator`, `mode`, `postMode` |
| `permissions` | `{}` | Replaces the parts of `agents.permissions` it names, for this repository |
| `autopilot` | off | `enabled: true` turns autopilot on for the repository (the app asks first when that makes a backlog of reviews). Optionally its own `settleHours`, `replySettleMinutes`, `gate`, `harness`, `agent` and `permissions` (`mode`, `sandbox`), each replacing the global value for this repository |
| `pathExcludes` | lock files, `vendor/`, generated files | Findings there go in the review body |

Precedence for agent, model, effort, context, mode, and post mode: this run, then the repository, then the harness's front matter (agent, model, effort, context, mode), then the global defaults. Model settings belong to an agent and are ignored for any other.

### Harnesses

A harness is the review prompt: markdown with YAML front matter in `harnesses/<id>.md`, editable under **Review Harnesses** in the sidebar, where a star marks the one Review uses (**Make Default** changes it) and each row sums up the tool, model, effort and context its orchestrator runs with, greyed where they come from Settings → Tools. Adding, duplicating and **Rename…** ask for a name and an id; changing the id moves the settings and run history that name the old one with it. A harness is only the middle of the prompt: PR Patrol puts its own opening before it (you are the orchestrator; read the context files first), and after it a closing line (write the findings file) and its contract (where the context files are, and the `findings.json` format). The editor shows those greyed around the body, and the preview shows the whole rendered prompt. A harness written before PR Patrol supplied the opening and closing gets a **Remove** button that takes the repeated text out. Its front matter's `brief: false` stops its runs writing a Change Brief, and the editor's **Brief** switch sets it.

### GitHub access

The token needs to read contents and metadata and to read and write pull requests. Writing pull requests also covers a split proposal's conversation comment and the pull requests Create Stack opens and edits (a fine-grained token's **Pull requests: write**; a classic token's `repo`). With SSO organisations it must be authorised for the organisation. A token from **Settings → GitHub** is stored in the Keychain.

### What is on disk

```
~/PRPatrol/
  config.yaml    harnesses/    state.sqlite    logs/
  mirrors/       one bare clone per repository
  worktrees/     pr-<n>: one per pull request under review; fix-<n>: the branch worktree that Fix Feedback,
                 Fix Stack, rebase sessions, Open Session and Split into Stack use, with their transcripts in
                 .prpatrol/sessions/ (a Fix Stack session's in the lowest pull request's), and a split's
                 split.json and split-created.json
  runs/          each run's prompt, context (with commits.json), findings, brief.json, transcript,
                 payload.json, posted.json, meta.json,
                 launch.json and instructions.json (what the agent was given), and agent-files/ for anything
                 else the agent left
```

Transcripts and run files contain the code under review and whatever the agent printed. Known token patterns are redacted, in posted findings too.

## Security

**Agents have full shell access, with permission prompts turned off.** A pull request that successfully injects instructions into the reviewing agent can run commands as you, and reach whatever your shell can reach: the `gh` login in the Keychain, SSH keys, cloud credentials, other files. Only review pull requests from people you would trust that far, and consider a dedicated account or machine otherwise.

What PR Patrol does to narrow this:

- A pull request can't configure the agent reviewing it. Instruction and rule files (`CLAUDE.md`, `AGENTS.md`, `GEMINI.md`, Cursor rules, Copilot instructions) are taken from the base branch, and the repository's hooks, MCP and language servers, settings, skills, commands, and subagent definitions are removed from the worktree. `docs/agent-cli-notes.md` records which files each agent CLI reads.
- PR Patrol's GitHub token stays out of the config, logs, prompts, run files, and the agent's environment, and `GH_TOKEN`/`GITHUB_TOKEN` are removed from it.
- The agent never needs GitHub: everything it reads is in the worktree, and only PR Patrol writes to GitHub, with a payload you can preview.
- Text from a pull request is never spliced into a shell command, and the terminal refuses clipboard reads requested by the program in it.

What it does **not** do:

- **Stop prompt injection.** Code, comments, and descriptions are all read by the agent. Base-branch instruction files that import other files can pull in files from the pull request; the briefing in Run Options flags an import of a file the pull request changes.
- **Isolate your own settings.** Your user-level hooks, MCP servers, and permissions apply to review sessions. For Claude Code, `agents.claude.extraArgs: ["--strict-mcp-config"]` is the flag for leaving MCP servers out (its effect hasn't been tested here).
- **Enforce `deniedCommands`.** Deny rules are friction. The same thing can be done another way, from a script or by spelling the command differently.
- **Guard what you switch off.** Leaving a base-branch instruction file out of a run (a switch, or `instructionExcludes`) also leaves out any guardrails in it; the agent still has full shell access.
- **Restrict Open Session.** It has every permission and no deny rules, so an agent in it that follows instructions injected into the pull request can do whatever your shell can.
- **Keep a session on the branch from pushing what it was talked into.** Fix Feedback, Fix Stack, a rebase session and Open Session may run `git push`, with your own git credentials, to the pull request's branch. Review comments are as untrusted as the code, so feedback that injects instructions can end up pushed. The session is attended and is told to push only once you agree (for a rebase session, the click on Rebase is that agreement, for the rebase alone), but nothing enforces that. A Fix Stack session can push to every pull request it fixes. A Split into Stack session pushes your branch and new branches named after it, each with a lease that refuses a branch that already exists. Rebase without a session is GitHub's own rebase: PR Patrol never runs `git rebase` or `git push` itself.
- **Vouch for what gets posted.** The agent's text goes out under your name: findings, the brief's mismatches and questions, answers, and a split proposal's comment. Known token patterns are blanked, links that aren't https are removed, and an image loads only from a domain in `review.imageDomains`, but the wording is the agent's, and its `@mentions` notify people, and bots that act on a mention, unless `review.allowMentions` is off. Code blocks and code spans are posted as written, as GitHub reads them. The link and image checks read ordinary Markdown and HTML, less than GitHub does, so each finished comment is also read with GitHub's own parser, on your Mac: one that would still load an image from elsewhere isn't posted on its own, and waits in Ready to Post. If you post it, it goes as it is. That parser is a pinned copy and can't see what GitHub does after parsing, so use `triage` or `pending`, or the preview, where it matters.

Claude Code asks whether you trust a folder the first time it opens it interactively, and each pull request's worktree is new. The highlighted answer is "No, exit". PR Patrol doesn't answer for you.

## Development

```sh
make test
PRPATROL_LIVE_REPO=owner/repo swift test --filter LiveReadTests     # reads a real repository
```

What a finished comment would load is tested against `Tests/Fixtures/render-corpus.json`, which records what GitHub's renderer loaded for each input. To ask GitHub again, through `gh` (`--write` records the answers):

```sh
python3 -I Tests/Fixtures/measure-render-corpus.py
```

`LiveWriteTests` **posts to a real pull request**, so point it only at a throwaway repository:

```sh
PRPATROL_LIVE_WRITE_REPO=owner/sandbox PRPATROL_LIVE_PR=1 swift test --filter LiveWriteTests
```

`LiveSandboxWriteTests` also writes (one comment thread, which it replies to and resolves). It runs only when `PRPATROL_LIVE_SANDBOX_REPO` ends in `-sandbox`:

```sh
PRPATROL_LIVE_SANDBOX_REPO=owner/x-sandbox PRPATROL_LIVE_SANDBOX_PR=2 PRPATROL_LIVE_SANDBOX_PATH=src/file.ts swift test --filter LiveSandboxWriteTests
```

`LiveWriteTests` uses a fake agent unless `PRPATROL_LIVE_AGENT=claude`. `PRPATROL_LIVE_HOME` keeps state between runs, `PRPATROL_LIVE_POSTMODE` picks the post mode, and `PRPATROL_LIVE_BAD_ANCHOR_PR` also checks how GitHub rejects a misplaced comment.

Logic is in `Sources/PRPatrolCore`, the app in `Sources/PRPatrol`, and each agent CLI's flags in its adapter under `Sources/PRPatrolCore/Agents`.

## License

MIT. See [LICENSE](LICENSE).
