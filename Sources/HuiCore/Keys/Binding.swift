import Foundation

public enum Binding: Hashable, Sendable {
    case prefixed(KeyChord)
    case direct(KeyChord)

    public static func parse(_ text: String) throws(KeyChordError) -> Binding {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let marker = "prefix+"
        if normalized.hasPrefix(marker) {
            let rest = String(normalized.dropFirst(marker.count))
            if rest.trimmingCharacters(in: .whitespaces).isEmpty { throw .missingKey }
            return .prefixed(try KeyChord.parse(rest))
        }
        return .direct(try KeyChord.parse(normalized))
    }
}
