import Foundation
import Security

public protocol TokenProviding: Sendable {
    func token(for host: GitHubHost) async throws -> String
    func invalidate(host: String) async
}

/// Tokens come from the gh CLI or the Keychain at runtime and are never written anywhere else.
public actor TokenProvider: TokenProviding {
    private let shell: LoginShell
    private let runner: any ProcessRunning
    private let keychain: KeychainTokens
    private let onToken: @Sendable (String) async -> Void
    private var cache: [String: String] = [:]

    public init(
        shell: LoginShell,
        runner: any ProcessRunning = SystemProcessRunner(),
        keychain: KeychainTokens = KeychainTokens(),
        onToken: @escaping @Sendable (String) async -> Void = { _ in }
    ) {
        self.shell = shell
        self.runner = runner
        self.keychain = keychain
        self.onToken = onToken
    }

    public func token(for host: GitHubHost) async throws -> String {
        let key = "\(host.auth.rawValue)/\(host.host.lowercased())"
        if let cached = cache[key] { return cached }
        let token: String
        switch host.auth {
        case .ghCLI:
            token = try await ghToken(host: host.host)
        case .keychainToken:
            guard let stored = try keychain.token(for: host.host) else {
                throw ProcessFailure(message: "No token is stored for \(host.host). Add one in Settings → GitHub.")
            }
            token = stored
        }
        await onToken(token)
        cache[key] = token
        return token
    }

    public func invalidate(host: String) {
        cache = cache.filter { !$0.key.hasSuffix("/\(host.lowercased())") }
    }

    private func ghToken(host: String) async throws -> String {
        guard let gh = await shell.locate("gh") else {
            throw ProcessFailure(message: "The gh CLI wasn't found. Install it, or store a token in Settings → GitHub.")
        }
        // Token variables are removed so they can't stand in for the identity gh has stored.
        let spec = ProcessSpec(
            executable: gh,
            arguments: ["auth", "token", "--hostname", host],
            environment: await shell.scrubbedEnvironment()
        )
        let result = try await runner.run(spec, timeout: .seconds(30))
        let token = result.outputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard result.succeeded, !token.isEmpty, !token.contains(where: \.isWhitespace) else {
            throw ProcessFailure(
                message: "gh has no token for \(host). Run: gh auth login --hostname \(host)"
            )
        }
        return token
    }
}

public struct KeychainTokens: Sendable {
    private let service: String

    public init(service: String = "dev.prpatrol.PRPatrol.github") {
        self.service = service
    }

    private func query(_ host: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: host.lowercased(),
        ]
    }

    public func token(for host: String) throws -> String? {
        var request = query(host)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw failure(status) }
        return String(data: data, encoding: .utf8)
    }

    public func store(_ token: String, for host: String) throws {
        try remove(for: host)
        var attributes = query(host)
        attributes[kSecValueData as String] = Data(token.utf8)
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else { throw failure(status) }
    }

    public func remove(for host: String) throws {
        let status = SecItemDelete(query(host) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw failure(status) }
    }

    private func failure(_ status: OSStatus) -> ProcessFailure {
        let text = SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"
        return ProcessFailure(message: "Keychain: \(text)")
    }
}

extension TokenProviding {
    /// Every token that can be had for `hosts`, for keeping them out of things.
    public func available(for hosts: [GitHubHost]) async -> Set<String> {
        var tokens: Set<String> = []
        for host in hosts {
            if let token = try? await token(for: host) { tokens.insert(token) }
        }
        return tokens
    }
}
