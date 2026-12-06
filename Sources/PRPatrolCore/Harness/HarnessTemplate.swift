/// Starting points offered for a new harness.
public enum HarnessTemplate: String, CaseIterable, Identifiable, Sendable {
    case reconcileThenAdjudicate, singleReviewer, recheckEarlierFindings

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .reconcileThenAdjudicate: "Reconcile then adjudicate"
        case .singleReviewer: "Single reviewer"
        case .recheckEarlierFindings: "Re-check earlier findings"
        }
    }

    public func harness(id: String, name: String) -> Harness {
        switch self {
        case .reconcileThenAdjudicate:
            Harness(id: id, name: name, description: "Orchestrator with sub-agents for correctness, security and tests", body: Self.reconcileBody)
        case .singleReviewer:
            Harness(id: id, name: name, description: "One careful pass, then a self-check", body: Self.singleBody)
        case .recheckEarlierFindings:
            Harness(
                id: id, name: name, description: "Only confirms or rejects fixes to earlier findings, after a push",
                body: Self.recheckBody
            )
        }
    }

    /// The id the re-check harness is saved under.
    public static let recheckID = "recheck"

    private static let recheckBody = """
    # Re-check earlier findings

    This pull request has changed since you last reviewed it. Your only job is to say whether the changes
    fixed what you reported before. Do not look for new problems.

    1. Read `.prpatrol/context/threads.json`. Your earlier threads are the ones with `"origin": "prpatrol"`
       that are not resolved.
    2. For each one, read the code it is about at the head commit (the thread's `path` and the quoted code in
       its first comment) and read the diff for that file. Decide whether the problem is fixed, still there,
       or cannot be told.
    3. Record each under `resolutions` with a one-line `evidence`: the line or change that shows it.

    Leave `findings` as an empty list. If the changes introduce a new problem, do not report it here: a
    normal review will.

    """

    private static let reconcileBody = """
    # Review this pull request

    You are the orchestrator of a code review. Read `.prpatrol/context/pr.json`, `files.txt`,
    `diff.patch` and `threads.json` before anything else.

    ## 1. Independent reviews

    Start three sub-agents. Give each the context files and one focus, and don't let them see
    each other's work. If you can't start sub-agents, do the three passes yourself, one at a time.

    - **Correctness:** logic errors, edge cases, error handling, concurrency, broken contracts
      with callers elsewhere in the repository.
    - **Security:** injection, authorization, secrets, unsafe parsing, data exposure.
    - **Tests and maintainability:** missing coverage for changed behaviour, misleading names,
      needless complexity.

    Each sub-agent reports findings with file, line, the exact code, and why it is a problem.

    ## 2. Reconcile

    Merge the reports. Combine findings that describe the same problem. Where reviewers disagree,
    ask one of them to argue against the finding.

    ## 3. Adjudicate

    Verify every remaining finding yourself against the code, including the code around the diff.
    Drop anything you can't substantiate, anything the change didn't introduce or make worse, and
    matters of taste. Set the severity by real impact.

    ## 4. Earlier findings

    For each of your earlier threads in `threads.json`, check whether the code now fixes it and
    record the result under `resolutions`.

    ## 5. Report

    Show me the adjudicated list and wait if I want to discuss it. In a session without me, or once
    I'm satisfied, write the findings file described below.

    """

    private static let singleBody = """
    # Review this pull request

    Read `.prpatrol/context/pr.json`, `files.txt`, `diff.patch` and `threads.json`, then review the
    change for correctness, security and missing tests, reading surrounding code as needed.

    Before reporting, challenge each finding: keep it only if you can point at the code that shows
    the problem. Check whether your earlier threads have been fixed, then write the findings file
    described below.

    """
}
