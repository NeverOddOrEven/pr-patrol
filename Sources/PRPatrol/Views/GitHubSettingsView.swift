import PRPatrolCore
import SwiftUI

struct GitHubSettings: View {
    @Environment(AppModel.self) private var model
    @State private var newHost = ""

    var body: some View {
        ForEach(model.config.github.hosts, id: \.host) { host in
            HostSection(host: host)
        }
        Section("Add a GitHub Enterprise Server") {
            HStack {
                TextField("Host", text: $newHost, prompt: Text("github.example.com"))
                Button("Add") {
                    let host = newHost.trimmingCharacters(in: .whitespaces)
                    newHost = ""
                    model.update { $0.github.hosts.append(GitHubHost(host: host)) }
                }
                .disabled(newHost.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }
}

private struct HostSection: View {
    @Environment(AppModel.self) private var model
    let host: GitHubHost
    @State private var token = ""
    @State private var result: String?
    @State private var testing = false

    var body: some View {
        Section(host.host) {
            Picker("Sign in with", selection: auth) {
                Text("gh CLI").tag(AuthMethod.ghCLI)
                Text("Token in Keychain").tag(AuthMethod.keychainToken)
            }
            if host.auth == .keychainToken {
                HStack {
                    SecureField("Token", text: $token)
                    Button("Save") { saveToken() }.disabled(token.isEmpty)
                }
            }
            HStack {
                Button("Test Connection") { test() }.disabled(testing)
                if testing { ProgressView().controlSize(.small) }
                if host.host != "github.com" {
                    Spacer()
                    Button("Remove", role: .destructive) {
                        let name = host.host
                        model.update { $0.github.hosts.removeAll { $0.host == name } }
                    }
                }
            }
            if let result { Text(result).textSelection(.enabled) }
        }
    }

    private var auth: Binding<AuthMethod> {
        Binding(
            get: { host.auth },
            set: { value in
                let name = host.host
                model.update { config in
                    guard let index = config.github.hosts.firstIndex(where: { $0.host == name }) else { return }
                    config.github.hosts[index].auth = value
                }
            }
        )
    }

    private func saveToken() {
        do {
            try KeychainTokens().store(token.trimmingCharacters(in: .whitespacesAndNewlines), for: host.host)
            token = ""
            result = "Token saved to the Keychain."
            Task { await model.forgetGitHubIdentity(host: host.host) }
        } catch {
            result = error.localizedDescription
        }
    }

    private func test() {
        testing = true
        Task {
            result = await model.testConnection(host)
            testing = false
        }
    }
}
