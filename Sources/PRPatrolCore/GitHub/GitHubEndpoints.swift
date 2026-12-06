import Foundation

public struct GitHubEndpoints: Equatable, Sendable {
    public let rest: URL
    public let graphQL: URL
    public let web: URL
    public let isEnterprise: Bool

    /// Host names are validated by `ConfigValidator` before they reach here.
    public init(host: String) {
        isEnterprise = host.lowercased() != "github.com"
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
