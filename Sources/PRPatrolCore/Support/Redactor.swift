import Foundation

/// Removes credentials from text headed for logs and transcripts.
public struct Redactor: Sendable {
    public static let placeholder = "[redacted]"

    private static let patterns: [(NSRegularExpression, String)] = [
        (#"gh[pousr]_[A-Za-z0-9]{16,}"#, placeholder),
        (#"github_pat_[A-Za-z0-9_]{20,}"#, placeholder),
        (#"sk-ant-[A-Za-z0-9_\-]{16,}"#, placeholder),
        // Only something shaped like a value: reviewed code says `Bearer \(token)` and `$TOKEN`.
        (#"(?i)(authorization:\s*(?:bearer|token|basic)\s+)[A-Za-z0-9._~+/=\-]{6,}"#, "$1\(placeholder)"),
        (#"(https?://)[^/\s:@"'`<>{}\\]+:[^/\s@"'`<>{}\\]+@"#, "$1\(placeholder)@"),
    ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

    private var secrets: Set<String> = []

    public init() {}

    /// Registers an exact value, for tokens with no recognizable shape (older GHES tokens are bare hex).
    public mutating func register(secret: String) {
        guard secret.count >= 8 else { return }
        secrets.insert(secret)
    }

    /// Redacts bytes that may not be valid text, changing nothing else.
    public func redact(_ data: Data) -> Data {
        guard let text = String(data: data, encoding: .isoLatin1) else { return data }
        return redact(text).data(using: .isoLatin1) ?? data
    }

    public func redact(_ text: String) -> String {
        var result = text
        for secret in secrets {
            result = result.replacingOccurrences(of: secret, with: Self.placeholder)
        }
        for (regex, template) in Self.patterns {
            result = regex.stringByReplacingMatches(
                in: result,
                range: NSRange(result.startIndex..., in: result),
                withTemplate: template
            )
        }
        return result
    }
}
