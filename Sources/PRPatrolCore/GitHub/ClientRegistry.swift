/// One client per configured host, kept so each host's identity and rate limit persist between polls.
public actor ClientRegistry: GitHubClientProviding {
    private let tokens: any TokenProviding
    private let transport: any HTTPTransport
    private var clients: [String: LiveGitHubClient] = [:]

    public init(tokens: any TokenProviding, transport: any HTTPTransport = URLSessionTransport()) {
        self.tokens = tokens
        self.transport = transport
    }

    public func client(for host: GitHubHost) -> any GitHubClient {
        let key = "\(host.auth.rawValue)/\(host.host.lowercased())"
        if let client = clients[key] { return client }
        let client = LiveGitHubClient(host: host, tokens: tokens, transport: transport)
        clients[key] = client
        return client
    }

    /// Forgets cached identities, after a sign-in or token change.
    public func reset() {
        clients = [:]
    }
}
