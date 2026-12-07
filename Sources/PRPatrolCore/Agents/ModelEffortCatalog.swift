import Foundation

/// PR Patrol's own record of the effort levels each model takes in each CLI, for what a CLI doesn't report itself.
///
/// Best effort: each list was read from the page named above it on 2026-12-07, and is wrong as soon as that page
/// changes. `agents.<agent>.modelEfforts` in config.yaml is read first, so a model that is new, or wrong here, can
/// be put right without a new build. The first entry that matches a model is the one used.
enum ModelEffortCatalog {
    private static func entries(_ efforts: [String], _ models: String...) -> [ModelEfforts] {
        models.map { ModelEfforts(model: $0, efforts: efforts) }
    }

    /// https://code.claude.com/docs/en/model-config#adjust-effort-level
    ///
    /// The aliases are listed as they resolve on the Anthropic API; other providers resolve some to older models.
    /// Models the page leaves out take no effort, and aren't listed here either, so they are reported as unknown.
    static let claudeCode: [ModelEfforts] =
        entries(["low", "medium", "high", "xhigh", "max"],
                "default", "best", "fable", "opus", "sonnet", "haiku", "opusplan",
                "*claude-fable-*", "*claude-opus-5*", "*claude-sonnet-5*", "*claude-haiku-5-5*",
                "*claude-opus-4-8*", "*claude-opus-4-7*")
        + entries(["low", "medium", "high", "max"], "*claude-opus-4-6*", "*claude-sonnet-4-6*")

    /// https://docs.grok.com/developers/model-capabilities/text/reasoning
    ///
    /// That page describes xAI's API, not Grok Build, whose own reference names no levels: this assumes Grok Build
    /// passes the level through and uses the API's model names.
    static let grokBuild: [ModelEfforts] =
        entries(["low", "medium", "high", "xhigh"], "grok-4.7*", "grok-4.6*")
        + entries(["low", "medium", "high"], "grok-4.5*")
        + entries(["none", "low", "medium"], "grok-4.3*")

    /// Empty: GitHub publishes which models have a reasoning level to choose, but not the levels
    /// (https://docs.github.com/en/copilot/reference/ai-models/supported-models). Copilot's servers decide them
    /// for each model, and only its `/model` picker shows them.
    static let copilot: [ModelEfforts] = []
}
