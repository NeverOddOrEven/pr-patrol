import CryptoKit
import Foundation

/// An entry of the brief that goes into the review body: a claim the code doesn't bear out, or a question for the author.
public struct PlannedBriefEntry: Equatable, Sendable, Identifiable {
    public enum Kind: Equatable, Sendable {
        case mismatch(BriefClaim)
        case question(BriefQuestion)
    }

    public enum Skip: Equatable, Sendable {
        /// A review of the user's on the pull request already carries it.
        case repeated
        case triagedOut
        /// The review body was full.
        case noRoom
    }

    public var kind: Kind
    public var fingerprint: String
    public var skipped: Skip?

    public var id: String {
        switch kind {
        case .mismatch(let claim): claim.id
        case .question(let question): question.id
        }
    }

    public var isSent: Bool { skipped == nil }
}

public enum BriefPosting {
    static let markerPrefix = "brief-"

    /// What a brief adds to a review, in the order it is posted: claims not found, then partial ones, then questions.
    public static func entries(_ document: BriefDocument) -> [PlannedBriefEntry] {
        let claims = (document.notFound + document.partial).map {
            PlannedBriefEntry(kind: .mismatch($0), fingerprint: fingerprint($0.claim, source: $0.source))
        }
        let questions = document.questions.map { PlannedBriefEntry(kind: .question($0), fingerprint: fingerprint($0.question, source: nil)) }
        return claims + questions
    }

    /// Of the text as normalised (lower case, whitespace collapsed) and, for a claim, its source, so that a later
    /// review saying the same thing in another case or wrapping is taken for a repeat.
    public static func fingerprint(_ text: String, source: String?) -> String {
        let parts = [source.map(normalized) ?? "question", normalized(text)].joined(separator: "\0")
        return "b" + SHA256.hash(data: Data(parts.utf8)).prefix(10).map { String(format: "%02x", $0) }.joined()
    }

    static func normalized(_ text: String) -> String {
        text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func marker(runID: String, _ entry: PlannedBriefEntry) -> Marker {
        Marker(runID: runID, findingID: markerPrefix + entry.id, fingerprint: entry.fingerprint)
    }

    /// Fingerprints of brief entries in bodies the user wrote.
    static func posted(in bodies: [String]) -> Set<String> {
        Set(bodies.flatMap(Marker.all).filter { $0.findingID.hasPrefix(markerPrefix) && !$0.fingerprint.isEmpty }.map(\.fingerprint))
    }
}
