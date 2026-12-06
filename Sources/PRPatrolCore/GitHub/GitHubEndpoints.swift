import Foundation

public struct GitHubEndpoints: Equatable, Sendable {
    public let rest: URL
    public let graphQL: URL
    public let web: URL
    public let isEnterprise: Bool

    /// Host names are validated by `ConfigValidator` before they reach here.
    public init(host: String) {
        // Lowercased, as a credential's host is: git asks for a password by the URL's spelling.
        let host = host.lowercased()
        isEnterprise = host != "github.com"
        web = URL(string: "https://\(host)")!
        if isEnterprise {
            rest = URL(string: "https://\(host)/api/v3")!
            graphQL = URL(string: "https://\(host)/api/graphql")!
        } else {
            rest = URL(string: "https://api.github.com")!
            graphQL = URL(string: "https://api.github.com/graphql")!
        }
    }

    public func cloneURL(for repo: RepoRef) -> String {
        "\(web.absoluteString)/\(repo.owner)/\(repo.name).git"
    }
}
