import Foundation

/// Canonical component comparisons prevent sibling-prefix and traversal escapes.
/// Services must revalidate each discovered URL before inspecting its metadata.
struct PermissionEngine: Sendable {
    func authorize(_ url: URL, permission: RuntimePermission) throws {
        guard url.isFileURL, permission.root.isFileURL else { throw PermissionError.outsideScope }
        if permission.mode == .universal { return }
        let root = permission.root.pathComponents
        let candidate = canonical(url).pathComponents
        guard candidate.count >= root.count,
              Array(candidate.prefix(root.count)) == root else { throw PermissionError.outsideScope }
    }

    /// Model arguments are strict relative paths. Do not normalise away a traversal attempt.
    func resolveRelative(_ path: String, permission: RuntimePermission, recoveryDestination: Bool = false) throws -> URL {
        let isAbsolute = path.hasPrefix("/")
        let isHomePath = path == "~" || path.hasPrefix("~/")
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        let validatedComponents = isAbsolute ? Array(components.dropFirst()) : components
        guard !path.isEmpty,
              (permission.mode == .universal || (!isAbsolute && !isHomePath)),
              !path.contains("\\"), !path.contains("\0"), path.utf8.count <= 1_024,
              validatedComponents.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count <= 255 })
        else { throw PermissionError.invalidRelativePath }
        if components.contains(where: { $0.lowercased().hasPrefix(".hira-") }) {
            guard recoveryDestination, components.count == 2, components.first == ".hira-recovery",
                  UUID(uuidString: String(components[1])) != nil else { throw PermissionError.reservedRecovery }
        }
        let url: URL
        if recoveryDestination {
            guard components.count == 2, components.first == ".hira-recovery",
                  UUID(uuidString: String(components[1])) != nil else { throw PermissionError.reservedRecovery }
            url = permission.recoveryRoot.appendingPathComponent(String(components[1]), isDirectory: false)
        } else if isAbsolute {
            url = URL(fileURLWithPath: path)
        } else if isHomePath {
            url = permission.searchRoot.appendingPathComponent(String(path.dropFirst(path == "~" ? 1 : 2)))
        } else {
            let base = permission.mode == .universal ? permission.searchRoot : permission.root
            url = base.appendingPathComponent(path)
        }
        try authorize(permission.root, permission: permission)
        if !recoveryDestination { try authorize(url, permission: permission) }
        else if permission.mode != .universal { try authorize(url, permission: permission) }
        return url
    }


    func authorize(_ operation: FileMutation, permission: RuntimePermission) throws {
        let destination = try resolveRelative(operation.destination, permission: permission, recoveryDestination: operation.isDelete)
        try authorizeMutation(destination, permission: permission)
        if let source = operation.source {
            let sourceURL = try resolveRelative(source, permission: permission)
            try authorizeMutation(sourceURL, permission: permission)
            guard source != operation.destination else { throw PermissionError.samePath }
        }
    }

    func descriptorPath(_ path: String, permission: RuntimePermission, recoveryDestination: Bool = false) throws -> String {
        let url = try resolveRelative(path, permission: permission, recoveryDestination: recoveryDestination)
        guard permission.mode == .universal else { return path }
        var nativePath = canonical(url).path
        // Foundation intentionally presents these stable user-facing aliases even though descriptor
        // traversal must start at their native, non-symlink locations.
        for (alias, native) in [("/var", "/private/var"), ("/tmp", "/private/tmp"), ("/etc", "/private/etc")] {
            if nativePath == alias || nativePath.hasPrefix(alias + "/") {
                nativePath = native + nativePath.dropFirst(alias.count)
                break
            }
        }
        return URL(fileURLWithPath: nativePath).pathComponents.dropFirst().joined(separator: "/")
    }

    func authorizeMutation(_ url: URL, permission: RuntimePermission) throws {
        try authorize(url, permission: permission)
        guard permission.mode == .universal else { return }
        let path = canonical(url).path
        let protectedExact: Set<String> = ["/", "/System", "/bin", "/sbin", "/usr", "/private"]
        let protectedPrefixes = ["/System/", "/bin/", "/sbin/", "/usr/bin/", "/usr/sbin/", "/private/etc/", "/private/var/db/", "/Library/LaunchDaemons/", "/Library/PrivilegedHelperTools/"]
        guard !protectedExact.contains(path), !protectedPrefixes.contains(where: path.hasPrefix) else {
            throw PermissionError.protectedSystemPath
        }
    }

    func canonical(_ url: URL) -> URL {
        // Resolve each ancestor even when the final leaf does not exist.
        var resolved = URL(fileURLWithPath: "/", isDirectory: true)
        for component in url.pathComponents where component != "/" {
            if component == "." { continue }
            if component == ".." { resolved.deleteLastPathComponent() }
            else { resolved = resolved.appendingPathComponent(component).resolvingSymlinksInPath() }
        }
        return resolved.standardizedFileURL
    }
}

enum PermissionError: LocalizedError {
    case noFolder, outsideScope, invalidRelativePath, samePath, reservedRecovery, protectedSystemPath
    var errorDescription: String? {
        switch self {
        case .noFolder: "Choose and authorise a folder first."
        case .outsideScope: "Outside authorised folder scope."
        case .invalidRelativePath: "Use a canonical file path without empty components, backslashes, or .. traversal."
        case .reservedRecovery: "Hira recovery and staging paths are reserved. Use History to restore a deleted file."
        case .samePath: "Source and destination must be different paths."
        case .protectedSystemPath: "Hira does not modify protected system locations. Choose a normal user-owned location."
        }
    }
}
