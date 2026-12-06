import Foundation

/// The hidden tag on everything PR Patrol posts. Only trust one on a comment the viewer wrote:
/// anyone can paste it.
public struct Marker: Equatable, Sendable {
    public var runID: String
    public var findingID: String
    public var fingerprint: String

    public init(runID: String, findingID: String, fingerprint: String) {
        self.runID = Self.sanitize(runID)
        self.findingID = Self.sanitize(findingID)
        self.fingerprint = Self.sanitize(fingerprint)
    }

    public var text: String {
        "<!-- prpatrol:v1 run=\(runID) id=\(findingID) fp=\(fingerprint) -->"
    }

    /// The last marker in a body, which is where PR Patrol puts its own.
    public static func parse(_ body: String) -> Marker? {
        all(body).last
    }

    /// A review body carries one marker for each finding it lists.
    public static func all(_ body: String) -> [Marker] {
        let pattern = /<!-- prpatrol:v1 run=([A-Za-z0-9._-]*) id=([A-Za-z0-9._-]*) fp=([A-Za-z0-9._-]*) -->/
        return body.matches(of: pattern).map {
            Marker(runID: String($0.1), findingID: String($0.2), fingerprint: String($0.3))
        }
    }

    static func sanitize(_ value: String) -> String {
        // Agents choose finding ids, and a marker has to fit alongside the finding it tags.
        String(value.unicodeScalars.prefix(100).map { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || "._-".unicodeScalars.contains(scalar))
                ? Character(scalar) : "-"
        })
    }
}
