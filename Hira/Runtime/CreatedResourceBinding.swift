import Foundation

/// Connects a later step (for example "open that folder") to the concrete path an earlier
/// `file.createFolder` step actually created, instead of trusting a second model-written path.
enum CreatedResourceBinding {
    static let keyPrefix = "createdFolder:"

    /// Case-, tilde-, and trailing-slash-insensitive form used only for matching, never for IO.
    static func normalized(_ path: String) -> String {
        var value = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("~/") { value.removeFirst(2) }
        while value.count > 1, value.hasSuffix("/") { value.removeLast() }
        return value.lowercased()
    }

    static func key(forCreatedPath path: String) -> String {
        keyPrefix + String(normalized(path).prefix(80 - keyPrefix.count))
    }

    /// True when `reference` names the folder created at `createdPath`, either by the same path
    /// or by its bare final component (the way a user refers to "the HiraV1Test folder").
    static func matches(_ reference: String, createdPath: String) -> Bool {
        let lhs = normalized(reference), rhs = normalized(createdPath)
        guard !lhs.isEmpty, !rhs.isEmpty else { return false }
        if lhs == rhs { return true }
        return !lhs.contains("/") && rhs.split(separator: "/").last.map(String.init) == lhs
    }

    /// Returns the concrete created path for `reference`, only when exactly one created folder matches.
    static func resolve(_ reference: String, in resources: [String: String]) -> String? {
        let created = resources.filter { $0.key.hasPrefix(keyPrefix) }.map(\.value)
        let candidates = Set(created.filter { matches(reference, createdPath: $0) })
        return candidates.count == 1 ? candidates.first : nil
    }
}
