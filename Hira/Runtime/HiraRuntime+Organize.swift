import Foundation
import PDFKit

/// How a loosely named item ("my report", "the Hira project") resolved.
enum LooseItemResolution: Equatable {
    case found(String)
    case ambiguous([String])
    case notFound
}

/// Read-only selection for file organisation. All paths are validated by PermissionEngine through
/// FileService; nothing here mutates the filesystem.
extension HiraRuntime {
    func organizeCandidates(_ spec: FileOrganizeSpec) async throws -> [DirectoryEntry] {
        let permission = try folders.permission()
        guard let folder = spec.sourceFolder, spec.sources.isEmpty else { return [] }
        let engine = PermissionEngine()
        let target = try engine.resolveRelative(spec.destinationFolder, permission: permission).standardizedFileURL.pathComponents
        return try await files.entries(inFolder: folder, permission: permission).filter { entry in
            guard spec.matches(entry) else { return false }
            let path = try engine.resolveRelative(entry.path, permission: permission).standardizedFileURL.pathComponents
            return !target.starts(with: path)
        }
    }

    /// An existing path is used as-is; otherwise a bounded name search must find exactly one item.
    func resolveLooseItem(_ reference: String) async throws -> LooseItemResolution {
        let permission = try folders.permission()
        let trimmed = FileService.trimmedFolder(reference)
        if (try? await files.itemExists(trimmed, permission: permission)) == true { return .found(trimmed) }
        // An explicit absolute path that does not exist is simply not there; never guess by name.
        if trimmed.hasPrefix("/") { return .notFound }
        let name = (trimmed as NSString).lastPathComponent
        let matches = try await files.findItems(named: name, permission: permission)
        let exact = matches.filter { ($0 as NSString).lastPathComponent.caseInsensitiveCompare(name) == .orderedSame }
        let candidates = exact.isEmpty ? matches : exact
        switch candidates.count {
        case 0: return .notFound
        case 1: return .found(candidates[0])
        default: return .ambiguous(Array(candidates.prefix(6)))
        }
    }

    /// Existing folders whose name is exactly `name` (bounded search; hidden and reserved items skipped).
    func existingFolders(named name: String) async throws -> [String] {
        let permission = try folders.permission()
        let matches = try await files.findItems(named: name, permission: permission, limit: 40)
        var result: [String] = []
        for match in matches where (match as NSString).lastPathComponent.caseInsensitiveCompare(name) == .orderedSame {
            if (try? await files.isFolder(match, permission: permission)) == true { result.append(match) }
        }
        return result
    }

    func itemExists(_ path: String) async throws -> Bool {
        try await files.itemExists(path, permission: folders.permission())
    }

    func isFolder(_ path: String) async throws -> Bool {
        try await files.isFolder(path, permission: folders.permission())
    }

    func keepBothDestination(for path: String) async throws -> String {
        try await files.keepBothDestination(for: path, permission: folders.permission())
    }

    /// Bounded plain text of one document for a conversational answer ("what's in this PDF?").
    /// Read-only; the text is used for the reply and never persisted.
    func readTextForConversation(_ path: String, limit: Int = 6_000) async throws -> String {
        let permission = try folders.permission()
        let url = try PermissionEngine().resolveRelative(FileService.trimmedFolder(path), permission: permission)
        try PermissionEngine().authorize(url, permission: permission)
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw TaskRuntimeExecutionError.notFound(path) }
        if url.pathExtension.lowercased() == "pdf" {
            guard let document = PDFDocument(url: url) else { throw TaskRuntimeExecutionError.notFound(path) }
            var text = ""
            for index in 0..<min(document.pageCount, 30) where text.count < limit {
                text += (document.page(at: index)?.string ?? "") + "\n"
            }
            return String(text.prefix(limit))
        }
        guard (values.fileSize ?? 0) <= 2_000_000 else { return "" }
        let data = try Data(contentsOf: url)
        return String(decoding: data.prefix(limit * 4), as: UTF8.self).prefix(limit).description
    }
}
