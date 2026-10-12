import Foundation

/// Runs on its own actor, keeping directory IO off the UI actor.
actor FileService {
    private let permissions = PermissionEngine()
    private let resultLimit = ModelContextLimits.fileResults
    private let scanLimit = ModelContextLimits.fileScanEntries

    func listFiles(permission: RuntimePermission) throws -> ActionResult {
        try scan(permission: permission, query: nil, recursive: false)
    }

    func searchFiles(permission: RuntimePermission, query: String) throws -> ActionResult {
        try scan(permission: permission, query: query, recursive: true)
    }

    func resolveOpenTarget(_ item: AuthorizedResourceItem, permission: RuntimePermission) throws -> URL {
        let url = try permissions.resolveRelative(item.relativePath, permission: permission)
        try permissions.authorize(url, permission: permission)
        let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey, .isPackageKey])
        guard values.isSymbolicLink != true,
              values.isDirectory == true || values.isRegularFile == true || values.isPackage == true,
              values.isDirectory == item.isDirectory || (values.isPackage == true && !item.isDirectory)
        else { throw MutationError.changed }
        return url
    }

    func inspectOpenTarget(path: String, permission: RuntimePermission) throws -> AuthorizedResourceItem {
        let url = try permissions.resolveRelative(path, permission: permission)
        try permissions.authorize(url, permission: permission)
        let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey, .isPackageKey])
        guard values.isSymbolicLink != true,
              values.isDirectory == true || values.isRegularFile == true || values.isPackage == true else {
            throw MutationError.changed
        }
        return AuthorizedResourceItem(relativePath: path, isDirectory: values.isDirectory == true, prospective: false)
    }

    private func scan(permission: RuntimePermission, query: String?, recursive: Bool) throws -> ActionResult {
        try PerformanceMonitor.shared.measure(.filesystem, operation: recursive ? "file search" : "file list") {
            let scope = searchScope(permission: permission, query: query)
            let root = scope.root
            try permissions.authorize(root, permission: permission)
            var directories = [root]
            var items: [FileItem] = []
            var matches = 0
            var visited = 0
            var skipped = 0
            var incomplete = false
            let needle = scope.query?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let queryTokens = needle?.split(whereSeparator: { $0.isWhitespace })
                .map(String.init).filter { !$0.isEmpty } ?? []
            scanLoop: while let directory = directories.popLast() {
                try Task.checkCancellation()
                try permissions.authorize(directory, permission: permission)
                // Never descend through links, including links changed since discovery.
                if try directory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true {
                    skipped += 1
                    continue
                }
                let children: [URL]
                do {
                    children = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                        options: [.skipsHiddenFiles]).sorted { $0.lastPathComponent < $1.lastPathComponent }
                } catch {
                    if directory == root { throw error }
                    skipped += 1
                    incomplete = true
                    continue
                }
                for child in children {
                    try Task.checkCancellation()
                    guard visited < scanLimit else { incomplete = true; break scanLoop }
                    visited += 1
                    do {
                        try permissions.authorize(child, permission: permission)
                        let values = try child.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey, .isPackageKey, .fileSizeKey, .contentModificationDateKey])
                        guard values.isSymbolicLink != true else { skipped += 1; continue }
                        let isDirectory = values.isDirectory == true
                        if recursive && isDirectory && values.isPackage != true { directories.append(child) }
                        let name = child.lastPathComponent
                        let searchableName = name.lowercased()
                        let matchesQuery = needle.map {
                            if $0.hasPrefix(".") {
                                return child.pathExtension.lowercased() == String($0.dropFirst())
                            }
                            return queryTokens.allSatisfy { token in
                                token == child.pathExtension.lowercased() || searchableName.contains(token)
                            }
                        } ?? true
                        guard matchesQuery, scope.query == nil || values.isRegularFile == true else { continue }
                        matches += 1
                        if items.count < resultLimit {
                            items.append(FileItem(filename: name,
                                relativePath: child.standardizedFileURL.pathComponents.dropFirst(permission.searchRoot.pathComponents.count).joined(separator: "/"),
                                fileExtension: child.pathExtension, isDirectory: isDirectory,
                                size: isDirectory ? nil : values.fileSize, modificationDate: values.contentModificationDate))
                        }
                    } catch {
                        skipped += 1
                        incomplete = true
                    }
                }
            }
            return ActionResult(items: items, totalMatchCount: matches, truncated: matches > items.count || incomplete,
                                scanIncomplete: incomplete, skippedCount: skipped)
        }
    }

    private func searchScope(permission: RuntimePermission, query: String?) -> (root: URL, query: String?) {
        guard permission.mode == .universal else { return (permission.root, query) }
        guard var query else { return (permission.searchRoot, nil) }
        let knownFolders: [(String, String)] = [
            ("desktop", "Desktop"), ("documents", "Documents"), ("downloads", "Downloads"),
            ("movies", "Movies"), ("music", "Music"), ("pictures", "Pictures")
        ]
        let lower = query.lowercased()
        if let match = knownFolders.first(where: { lower.contains($0.0) }) {
            query = query.replacingOccurrences(of: match.0, with: "", options: .caseInsensitive)
            for word in ["find", "my", "in", "folder", "latest", "newest"] {
                query = query.replacingOccurrences(of: word, with: "", options: .caseInsensitive)
            }
            query = query.trimmingCharacters(in: .whitespacesAndNewlines)
            return (permission.searchRoot.appendingPathComponent(match.1, isDirectory: true), query.isEmpty ? nil : query)
        }
        return (permission.searchRoot, query)
    }
}
