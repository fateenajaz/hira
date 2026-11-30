import Foundation

/// One logical organise request ("move all PDFs from Downloads into Documents/PDFs"). The model only
/// describes intent; `FileService` computes the concrete selection deterministically and every item is
/// moved or copied through the verified transaction path, producing one undoable task.
struct FileOrganizeSpec: Codable, Sendable, Equatable {
    enum Operation: String, Codable, Sendable { case move, copy }

    var operation: Operation = .move
    /// Explicit items (from a follow-up like "move those", or a named file). Empty means "use the filter".
    var sources: [String] = []
    /// Folder whose immediate children are filtered when `sources` is empty.
    var sourceFolder: String?
    /// Lowercased extensions without dots, e.g. ["pdf"]. Empty means any.
    var extensions: [String] = []
    var nameContains: String?
    var olderThanDays: Int?
    /// Screenshot heuristic: macOS "Screenshot …"/"Screen Shot …" image names.
    var screenshotsOnly = false
    var includeFolders = false
    var destinationFolder: String
    var requireNewDestination: Bool?
    /// Nil means use the user's Files setting (default Keep Both). "replace" only when explicitly asked.
    var collision: CollisionPolicy?

    var summary: String {
        let verb = operation == .move ? "Move" : "Copy"
        let what: String
        if !sources.isEmpty {
            what = sources.count == 1 ? (sources[0] as NSString).lastPathComponent : "\(sources.count) items"
        } else {
            var parts: [String] = []
            if screenshotsOnly { parts.append("screenshots") }
            else if !extensions.isEmpty { parts.append(extensions.map { $0.uppercased() + "s" }.joined(separator: "/")) }
            else { parts.append(includeFolders ? "items" : "files") }
            if let nameContains, !nameContains.isEmpty { parts.append("named “\(nameContains)”") }
            if let olderThanDays { parts.append("older than \(olderThanDays) days") }
            what = parts.joined(separator: " ") + (sourceFolder.map { " from \($0)" } ?? "")
        }
        return "\(verb) \(what) to \(destinationFolder)"
    }

    /// Deterministic filter applied to one folder entry.
    func matches(_ entry: DirectoryEntry, now: Date = Date()) -> Bool {
        if entry.isDirectory && !entry.isPackage && !includeFolders { return false }
        let name = entry.name.lowercased()
        let ext = (entry.name as NSString).pathExtension.lowercased()
        if screenshotsOnly {
            let imageTypes: Set<String> = ["png", "jpg", "jpeg", "heic", "tiff", "gif"]
            guard (name.hasPrefix("screenshot") || name.hasPrefix("screen shot")), imageTypes.contains(ext) else { return false }
        }
        if !extensions.isEmpty, !extensions.map({ $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". ")) }).contains(ext) {
            return false
        }
        if let nameContains, !nameContains.isEmpty, !name.contains(nameContains.lowercased()) { return false }
        if let olderThanDays {
            guard let modified = entry.modificationDate,
                  now.timeIntervalSince(modified) > Double(olderThanDays) * 86_400 else { return false }
        }
        return true
    }
}

/// Persisted rollback record for one organise step: every transaction in execution order.
struct OrganizeRollbackToken: Codable, Sendable, Equatable {
    var transactions: [UUID]
}
