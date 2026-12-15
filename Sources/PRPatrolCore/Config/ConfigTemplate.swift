/// The commented `config.yaml` written on first launch. It must decode to `Config()`.
enum ConfigTemplate {
    static let text = """
    # PR Patrol configuration. Edits are picked up while the app runs.
    # Saving from the app rewrites this file and drops comments.

    pollIntervalMinutes: 15

    power:
      preventIdleSleep: whileReviewing    # whileReviewing | whileRunning | never

    notifications:
      dockBadge: true
      dockBadgeCounts: yourMove           # yourMove | unseen
      dockBounce: false
      systemNotifications: false          # master switch for pop-ups
      menuBarExtra: false                 # unseen count and a quick PR list in the menu bar
      events:
        newPR: true
        prUpdated: true
        threadReply: true
        threadResolved: true
        mentioned: true
        reviewFinished: true
        reviewFailed: true
        # reviewSubmitted: true           # my PRs; follows threadReply when not set
        # newFeedback: true               # my PRs; follows threadReply when not set
        findingsReady: false              # interactive sessions
        stackFixLost: true                # a fix a finding was posted as waiting for, higher in the stack, may be gone
        autopilotPosted: true             # autopilot or a sweep posted a review on its own
        autopilotHeld: true               # a review autopilot or a sweep made waits in Ready to Post

    github:
      hosts:
        - host: github.com
          auth: ghCLI                     # ghCLI | keychainToken
        # - host: github.example.com      # GitHub Enterprise Server
        #   auth: ghCLI

    ownPRs:
      enabled: true
      requireLabel: false
      includeDrafts: true
      trackAllFeedback: true

    agents:
      default: cursor                     # cursor | claude | copilot | grok
      claude:
        binary: auto                      # or a full path
        orchestrator: { effort: high, context: default }   # add model: to pin one
        extraArgs: []
        timeoutMinutes: 60                # headless only
        modelEfforts: []                  # - { model: "claude-opus-6*", efforts: [low, medium, high] }
      cursor:
        binary: auto
        orchestrator: { effort: high, context: default }
        extraArgs: []
        timeoutMinutes: 60
        modelSlugs: []                    # - { model: x, effort: high, context: default, slug: x-high }
      copilot:
        binary: auto
        orchestrator: { effort: high, context: default }
        extraArgs: []
        timeoutMinutes: 60
      grok:
        binary: auto
        orchestrator: { effort: high, context: default }
        extraArgs: []
        timeoutMinutes: 60
      permissions:                        # for every tool and harness; a repository can replace any part
        mode: standard                    # restricted | auto | standard | allowAll
        sandbox: false                    # run shell commands in the tool's own sandbox, where it has one
        directories: []                   # folders outside the worktree the agent may use: absolute or ~/ paths
        urls: []                          # sites Copilot may fetch without asking
        allowedCommands: [git diff, git log, git show, git blame, rg, ls]   # run without asking in restricted mode
        deniedCommands: [gh, curl, wget, git push]

    review:
      mode: interactive                   # interactive | headless
      maxConcurrent: 2
      postMode: comment                   # comment | pending | triage
      interactivePost: confirm            # confirm | auto
      minSeverity: low                    # critical | high | medium | low | nit
      maxInlineComments: 30
      defaultHarness: deep-review         # what Review uses; a repository can choose its own
      attributionFooter: true
      resolveFixed: true
      allowMentions: true                 # false makes an @mention in the agent's text notify nobody
      imageDomains: []                    # where an image in the agent's text may load from, such as example.com
      talkToAuthorAfter: 2                # rounds on one thread before PR Patrol stops drafting answers to it
      # editorApp: Zed                  # opens a finding's file; the plain-text editor when not set

    autopilot:                            # reviews PR Patrol starts on its own, in repositories that turn it on
      settleHours: 4                      # how long a pull request's content must stay unchanged first
      replySettleMinutes: 30              # how long a reply to a thread of PR Patrol's waits before a run answers it
      # dailyLimit: 10                    # the most automatic reviews started in a day; no limit when not set
      gate: false                         # true holds findings in Ready to Post instead of posting them
      # confidenceFloor: 0.5              # findings below this wait in Ready to Post; none when not set
      permissions:                        # at most what a review you start has in the same repository
        mode: auto                        # restricted | auto | standard | allowAll
        sandbox: false                    # on if this or the repository's permissions turn it on

    storage:
      runRetentionDays: 90

    repositories: []
    # repositories:
    #   - name: owner/repo
    #     host: github.com
    #     enabled: true
    #     requiredLabels: ["ready for review"]
    #     labelMatch: all                 # all | any
    #     excludedLabels: []
    #     skipDrafts: true
    #     skipAuthors: []
    #     defaultHarness: recheck         # this repository's own; review.defaultHarness when not set
    #     harnesses: []                   # allow-list; empty allows all
    #     agentOverrides: {}              # agent, orchestrator, mode, postMode
    #     permissions: {}                 # replaces the parts of agents.permissions it names
    #     pathExcludes: ["**/*.lock", "vendor/**", "**/*.generated.*"]
    #     muted: false                    # stays listed, with no badge and no notification
    #     instructionExcludes: []         # base-branch instruction files never given to the agent, e.g. ["docs/AGENTS.md", "CLAUDE.local.md"]
    #     stackAware: true                # tell a review of a stacked pull request about the ones above it
    #     talkToAuthorAfter: 3            # rounds on one thread here before answers stop; review.talkToAuthorAfter when not set
    #     autopilot:                      # off unless enabled; the global autopilot settings fill in what is left out
    #       enabled: true
    #       settleHours: 2
    #       replySettleMinutes: 10
    #       gate: true
    #       harness: quick-pass           # for a cheaper first pass; the repository's own harness when not set
    #       agent: claude
    #       permissions: {}               # mode and sandbox, in place of the global autopilot ones
    #     grok:                           # Grok Build only; all off unless set
    #       trust: false                  # --trust, so base-branch AGENTS.md is read; records a grant for each worktree folder
    #       hardened: false               # --no-memory, and deny reads of .grok/auth.json
    #       sandbox: ""                   # "", workspace, read-only or strict (--sandbox); strict may stop git reaching the mirror

    """
}
