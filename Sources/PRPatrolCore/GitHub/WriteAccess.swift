/// What a token needs for PR Patrol's writes to a repository, and what it lacks, as far as GitHub says
/// (`docs/agent-cli-notes.md`, "GitHub writes"). Nothing is written to find out.
public enum WriteAccess {
    /// - Parameter scopes: A classic token's scopes, or nil for a token whose permissions GitHub doesn't list.
    public static func describe(scopes: [String]?, host: String) -> String {
        guard let scopes else {
            return "GitHub doesn't list a fine-grained token's permissions. Posting reviews and split proposals, and "
                + "creating a split's pull requests, need Pull requests: write on this repository; whether the token has it "
                + "shows at the first write."
        }
        if scopes.contains("repo") {
            return "The token's repo scope covers posting reviews and split proposals, and creating a split's pull requests."
        }
        let refresh = "Run gh auth refresh --hostname \(host) --scopes repo, or store a token with it."
        if scopes.contains("public_repo") {
            return "The token has public_repo but not repo, so it can write to public repositories only. \(refresh)"
        }
        return "The token lacks the repo scope, which posting reviews and split proposals, and creating a split's pull "
            + "requests, need. \(refresh)"
    }
}
