import Foundation

struct DirectoryEntry: Sendable, Equatable {
    let name: String
    /// Path in the same form the caller supplied the folder (home-relative, root-relative, or absolute).
    let path: String
    let isDirectory: Bool
    let isPackage: Bool
    let modificationDate: Date?
}

/// Read-only selection helpers. Semantic intent (which files) comes from the router; the concrete
/// selection is computed here deterministically, then each item is mutated through the transaction path.
extension FileService {
    /// Immediate, non-hidden children of a folder; symbolic links and Hira's reserved items are skipped.
    func entries(inFolder folder: String, permission: RuntimePermission) throws -> [DirectoryEntry] {
        let engine = PermissionEngine()
        let base = Self.trimmedFolder(folder)
        let url = try engine.resolveRelative(base, permission: permission)
        try engine.authorize(url, permission: permission)
        let keys: [URLResourceKey] = [.isSymbolicLinkKey, .isDirectoryKey, .isPackageKey, .contentModificationDateKey]
        let children = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys,
                                                                  options: [.skipsHiddenFiles])
        return try children.compactMap { child in
            let name = child.lastPathComponent
            guard !name.lowercased().hasPrefix(".hira-") else { return nil }
            let values = try child.resourceValues(forKeys: Set(keys))
            guard values.isSymbolicLink != true else { return nil }
            try engine.authorize(child, permission: permission)
            return DirectoryEntry(name: name, path: base + "/" + name, isDirectory: values.isDirectory == true,
                                  isPackage: values.isPackage == true, modificationDate: values.contentModificationDate)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Whether an item (file, folder, or anything else) exists at a path, without following symlinks.
    func itemExists(_ path: String, permission: RuntimePermission) throws -> Bool {
        let url = try PermissionEngine().resolveRelative(Self.trimmedFolder(path), permission: permission)
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    func isFolder(_ path: String, permission: RuntimePermission) throws -> Bool {
        let url = try PermissionEngine().resolveRelative(Self.trimmedFolder(path), permission: permission)
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    /// Finder-style "Keep Both" name: "report.pdf" → "report 2.pdf", "Archive" → "Archive 2".
    func keepBothDestination(for path: String, permission: RuntimePermission) throws -> String {
        guard try itemExists(path, permission: permission) else { return path }
        let (parent, name) = Self.split(path)
        let ext = (name as NSString).pathExtension
        var stem = ext.isEmpty ? name : (name as NSString).deletingPathExtension
        var number = 2
        if let match = stem.range(of: #" (\d+)$"#, options: .regularExpression),
           let existing = Int(stem[match].trimmingCharacters(in: .whitespaces)) {
            number = existing + 1
            stem.removeSubrange(match)
        }
        for candidateNumber in number..<(number + 999) {
            let candidateName = ext.isEmpty ? "\(stem) \(candidateNumber)" : "\(stem) \(candidateNumber).\(ext)"
            let candidate = parent.isEmpty ? candidateName : parent + "/" + candidateName
            if try !itemExists(candidate, permission: permission) { return candidate }
        }
        throw MutationError.destinationExists
    }

    /// Bounded name search that includes folders (unlike file search), for references like
    /// "my report" or "the Hira project". Hidden and reserved items are never returned.
    func findItems(named query: String, permission: RuntimePermission, limit: Int = 20) throws -> [String] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return [] }
        let tokens = needle.split(whereSeparator: \.isWhitespace).map(String.init)
        let root = permission.mode == .universal ? permission.searchRoot : permission.root
        var directories: [(URL, Int)] = [(root, 0)]
        var results: [String] = []
        var visited = 0
        while let (directory, depth) = directories.popLast(), results.count < limit, visited < 20_000 {
            guard let children = try? FileManager.default.contentsOfDirectory(at: directory,
                includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey, .isPackageKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for child in children {
                visited += 1
                let name = child.lastPathComponent.lowercased()
                guard !name.hasPrefix(".hira-"),
                      let values = try? child.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey, .isPackageKey]),
                      values.isSymbolicLink != true else { continue }
                if tokens.allSatisfy(name.contains) {
                    results.append(child.standardizedFileURL.pathComponents
                        .dropFirst(permission.searchRoot.pathComponents.count).joined(separator: "/"))
                }
                // Library and system trees are not where users keep documents; keep the walk fast.
                if values.isDirectory == true, values.isPackage != true, depth < 6, name != "library" {
                    directories.insert((child, depth + 1), at: 0)
                }
            }
        }
        return results
    }

    static func trimmedFolder(_ path: String) -> String {
        var value = path.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.count > 1, value.hasSuffix("/") { value.removeLast() }
        return value
    }

    static func split(_ path: String) -> (parent: String, name: String) {
        let trimmed = trimmedFolder(path)
        guard let slash = trimmed.lastIndex(of: "/") else { return ("", trimmed) }
        return (String(trimmed[..<slash]), String(trimmed[trimmed.index(after: slash)...]))
    }
}
