import Foundation
import CryptoKit
import Darwin

/// Native descriptor-relative operations keep writes anchored to validated directories.
/// No general removal API is exposed: unlink is limited to verified undo or our copy staging file.
extension FileService {
    func prepare(_ operation: FileMutation, permission: RuntimePermission) throws -> PreparedMutation {
        try Task.checkCancellation()
        if operation.isDelete {
            let root = try openRoot(permission)
            var recoveryComponents = try PermissionEngine().descriptorPath(operation.destination, permission: permission, recoveryDestination: true)
                .split(separator: "/").map(String.init)
            recoveryComponents.removeLast()
            let recoveryPath = recoveryComponents.joined(separator: "/")
            let recoveryParent = try parentDirectory(root: root, path: recoveryPath)
            let recoveryName = String(recoveryPath.split(separator: "/").last!)
            var info = stat()
            if fstatat(recoveryParent.raw, recoveryName, &info, AT_SYMLINK_NOFOLLOW) != 0 {
                guard errno == ENOENT else { throw failure() }
                return try prepareWithNewParent(operation, permission: permission)
            }
        }
        let locations = try locations(for: operation, permission: permission)
        try requireAbsent(parent: locations.destinationParent.raw, name: locations.destinationName)
        let source = try locations.sourceParent.map { parent in
            try sourceFingerprint(parent: parent.raw, name: operation.source!.split(separator: "/").last.map(String.init)!)
        }
        return PreparedMutation(operation: operation, permission: permission,
            rootIdentity: try identity(locations.root.raw),
            sourceParent: try locations.sourceParent.map { try identity($0.raw) },
            destinationParent: try identity(locations.destinationParent.raw), sourceFingerprint: source)
    }

    func prepareWithNewParent(_ operation: FileMutation, permission: RuntimePermission) throws -> PreparedMutation {
        try PermissionEngine().authorize(operation, permission: permission)
        let root = try openRoot(permission)
        let engine = PermissionEngine()
        let sourcePath = try operation.source.map { try engine.descriptorPath($0, permission: permission) }
        let sourceParent = try sourcePath.map { try parentDirectory(root: root, path: $0) }
        let source = try sourceParent.map { try sourceFingerprint(parent: $0.raw, name: String(operation.source!.split(separator: "/").last!)) }
        return PreparedMutation(operation: operation, permission: permission, rootIdentity: try identity(root.raw),
            sourceParent: try sourceParent.map { try identity($0.raw) }, destinationParent: nil, sourceFingerprint: source)
    }

    func perform(_ initial: PreparedMutation) throws -> MutationReceipt {
        try Task.checkCancellation()
        var prepared = initial
        let operation = prepared.operation
        if operation.isDelete && prepared.destinationParent == nil {
            let checked = try prepareWithNewParent(operation, permission: prepared.permission)
            guard checked.rootIdentity == prepared.rootIdentity, checked.sourceParent == prepared.sourceParent,
                  checked.sourceFingerprint == prepared.sourceFingerprint else { throw MutationError.changed }
            let root = try openRoot(prepared.permission)
            var recoveryComponents = try PermissionEngine().descriptorPath(operation.destination, permission: prepared.permission, recoveryDestination: true)
                .split(separator: "/").map(String.init)
            recoveryComponents.removeLast()
            let recoveryPath = recoveryComponents.joined(separator: "/")
            let recoveryParent = try parentDirectory(root: root, path: recoveryPath)
            let recoveryName = String(recoveryPath.split(separator: "/").last!)
            if mkdirat(recoveryParent.raw, recoveryName, 0o700) != 0 && errno != EEXIST { throw failure() }
            let actual = try prepare(operation, permission: prepared.permission)
            guard actual.rootIdentity == prepared.rootIdentity, actual.sourceParent == prepared.sourceParent, actual.sourceFingerprint == prepared.sourceFingerprint else { throw MutationError.changed }
            prepared = actual
        }
        let locations = try locations(for: operation, permission: prepared.permission)
        try verifyParents(locations, prepared: prepared)
        let parent = locations.destinationParent.raw
        let name = locations.destinationName
        try requireAbsent(parent: parent, name: name)
        switch operation {
        case .createFolder:
            guard mkdirat(parent, name, 0o755) == 0 else { throw failure() }
            let directory = try directory(parent: parent, name: name)
            return MutationReceipt(prepared: prepared, fingerprint: try fingerprint(directory, directory: true))
        case .copy, .move, .delete:
            let sourceParent = locations.sourceParent!.raw
            let sourceName = operation.source!.split(separator: "/").last.map(String.init)!
            guard let expected = prepared.sourceFingerprint else { throw MutationError.changed }
            // Folders are pinned by identity; regular files additionally by size, mtime, and SHA-256.
            if expected.isDirectory {
                let folder = try directory(parent: sourceParent, name: sourceName)
                guard try identity(folder.raw) == expected.identity else { throw MutationError.changed }
            } else {
                guard try fingerprint(regularFile(parent: sourceParent, name: sourceName)) == expected else {
                    throw MutationError.changed
                }
            }
            if case .copy = operation {
                return try copyStaged(sourceParent: sourceParent, sourceName: sourceName,
                                      destinationParent: parent, name: name, prepared: prepared)
            }
            guard try entryIdentity(parent: sourceParent, name: sourceName) == expected.identity else {
                throw MutationError.changed
            }
            if renameatx_np(sourceParent, sourceName, parent, name, UInt32(RENAME_EXCL)) == 0 {
                return MutationReceipt(prepared: prepared, fingerprint: expected)
            }
            // Different volumes cannot be renamed atomically. Only an ordinary move may fall back to
            // copy → verify → publish → park the original in recovery; it never erases the original.
            guard errno == EXDEV, case .move = operation else { throw failure() }
            return try crossVolumeMove(sourceParent: sourceParent, sourceName: sourceName,
                                       destinationParent: parent, name: name, prepared: prepared)
        }
    }

    func undo(_ transaction: FileTransaction, permission: RuntimePermission) throws {
        try Task.checkCancellation()
        guard transaction.prepared.permission.id == permission.id else { throw MutationError.wrongScope }
        let prepared = transaction.prepared
        guard let expected = transaction.destinationFingerprint else { throw MutationError.io("This operation has no verified completion record. Inspect the files before continuing.") }
        let locations = try locations(for: prepared.operation, permission: permission)
        try verifyParents(locations, prepared: prepared)
        let parent = locations.destinationParent.raw
        let name = locations.destinationName
        switch prepared.operation {
        case .createFolder:
            let folder = try directory(parent: parent, name: name)
            guard try identity(folder.raw) == expected.identity,
                  try entryIdentity(parent: parent, name: name) == expected.identity else {
                throw MutationError.changed
            }
            // Unlike FileManager.removeItem, AT_REMOVEDIR can never recursively delete user data.
            guard unlinkat(parent, name, AT_REMOVEDIR) == 0 else { throw failure() }
        case .copy, .move, .delete:
            // Guard: the item at the destination must still be the one Hira put there.
            if expected.isDirectory {
                let folder = try directory(parent: parent, name: name)
                guard try identity(folder.raw) == expected.identity,
                      try entryIdentity(parent: parent, name: name) == expected.identity else {
                    throw MutationError.io("Undo stopped: the folder at the destination is no longer the one Hira moved. Nothing was changed.")
                }
            } else {
                let file = try regularFile(parent: parent, name: name)
                guard try fingerprint(file) == expected,
                      try entryIdentity(parent: parent, name: name) == expected.identity else {
                    throw MutationError.io("Undo stopped: the file was modified after Hira moved it. Nothing was changed, so your newer version is safe.")
                }
            }
            if case .copy = prepared.operation {
                if expected.isDirectory {
                    // A copied folder may since hold user changes; park it in recovery instead of erasing.
                    try parkInSiblingRecovery(parent: parent, name: name)
                } else {
                    guard unlinkat(parent, name, 0) == 0 else { throw failure() }
                }
            } else {
                let originalParent = locations.sourceParent!.raw
                let originalName = prepared.operation.source!.split(separator: "/").last.map(String.init)!
                try requireAbsent(parent: originalParent, name: originalName)
                if let recovery = transaction.crossVolumeRecovery {
                    try undoCrossVolumeMove(destinationParent: parent, name: name, originalParent: originalParent,
                                            originalName: originalName, recovery: recovery)
                } else {
                    guard renameatx_np(parent, name, originalParent, originalName, UInt32(RENAME_EXCL)) == 0 else { throw failure() }
                }
            }
        }
    }

    func locations(for operation: FileMutation, permission: RuntimePermission) throws -> MutationLocations {
        let engine = PermissionEngine()
        try engine.authorize(operation, permission: permission)
        let root = try openRoot(permission)
        let destinationPath = try engine.descriptorPath(operation.destination, permission: permission, recoveryDestination: operation.isDelete)
        let sourcePath = try operation.source.map { try engine.descriptorPath($0, permission: permission) }
        let destinationParent = try parentDirectory(root: root, path: destinationPath)
        let sourceParent = try sourcePath.map { try parentDirectory(root: root, path: $0) }
        return MutationLocations(root: root, sourceParent: sourceParent, destinationParent: destinationParent,
                                 destinationName: String(destinationPath.split(separator: "/").last!))
    }

    func rootIdentity(permission: RuntimePermission) throws -> FileIdentity {
        let root = try openRoot(permission)
        return try identity(root.raw)
    }

    func openRoot(_ permission: RuntimePermission) throws -> FileDescriptor {
        try PermissionEngine().authorize(permission.root, permission: permission)
        // Foundation shortens /private/tmp to /tmp even after resolving symlinks.
        // Use the native spelling for descriptor traversal, then recheck the fixed grant.
        guard let nativePath = realpath(permission.root.path, nil) else { throw failure() }
        defer { free(nativePath) }
        let nativeRoot = URL(fileURLWithPath: String(cString: nativePath))
        try PermissionEngine().authorize(nativeRoot, permission: permission)
        // Walk the actual absolute root one component at a time, never following symlinks.
        var root = FileDescriptor(open("/", O_SEARCH | O_CLOEXEC))
        guard root.raw >= 0 else { throw failure() }
        for component in nativeRoot.pathComponents where component != "/" {
            root = try directory(parent: root.raw, name: component)
        }
        return root
    }

    func verifyParents(_ locations: MutationLocations, prepared: PreparedMutation) throws {
        guard try identity(locations.root.raw) == prepared.rootIdentity,
              try identity(locations.destinationParent.raw) == prepared.destinationParent,
              try locations.sourceParent.map({ try identity($0.raw) }) == prepared.sourceParent else {
            throw MutationError.changed
        }
    }

    func parentDirectory(root: FileDescriptor, path: String) throws -> FileDescriptor {
        var parent = root
        for component in path.split(separator: "/").dropLast() {
            parent = try directory(parent: parent.raw, name: String(component))
        }
        return parent
    }

    func directory(parent: Int32, name: String) throws -> FileDescriptor {
        let descriptor = openat(parent, name, O_SEARCH | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw failure() }
        return FileDescriptor(descriptor)
    }

    func regularFile(parent: Int32, name: String) throws -> FileDescriptor {
        let descriptor = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw failure() }
        let file = FileDescriptor(descriptor)
        let metadata = try metadata(file.raw)
        guard metadata.st_mode & S_IFMT == S_IFREG, metadata.st_nlink == 1 else { throw MutationError.regularFilesOnly }
        return file
    }

    func requireAbsent(parent: Int32, name: String) throws {
        var info = stat()
        if fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 { throw MutationError.destinationExists }
        guard errno == ENOENT else { throw failure() }
    }

    func metadata(_ descriptor: Int32) throws -> stat {
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw failure() }
        return info
    }

    func identity(_ descriptor: Int32) throws -> FileIdentity {
        let info = try metadata(descriptor)
        return FileIdentity(device: UInt64(UInt32(bitPattern: info.st_dev)), inode: UInt64(info.st_ino))
    }

    func entryIdentity(parent: Int32, name: String) throws -> FileIdentity {
        var info = stat()
        guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw failure() }
        return FileIdentity(device: UInt64(UInt32(bitPattern: info.st_dev)), inode: UInt64(info.st_ino))
    }

    func fingerprint(_ file: FileDescriptor, directory: Bool = false) throws -> FileFingerprint {
        let before = try metadata(file.raw)
        var digest: String?
        if !directory {
            guard before.st_mode & S_IFMT == S_IFREG, before.st_nlink == 1 else { throw MutationError.regularFilesOnly }
            guard lseek(file.raw, 0, SEEK_SET) >= 0 else { throw failure() }
            let handle = FileHandle(fileDescriptor: file.raw, closeOnDealloc: false)
            var hash = SHA256()
            do {
                while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
                    try Task.checkCancellation()
                    hash.update(data: chunk)
                }
            } catch { throw MutationError.io("Could not hash the file safely.") }
            digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        }
        let after = try metadata(file.raw)
        guard before.st_size == after.st_size,
              before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
              before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
              before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else { throw MutationError.changed }
        return FileFingerprint(identity: try identity(file.raw), size: Int64(after.st_size),
            modifiedSeconds: Int64(after.st_mtimespec.tv_sec), modifiedNanoseconds: Int64(after.st_mtimespec.tv_nsec), sha256: digest)
    }

    func failure() -> MutationError {
        switch errno {
        case EEXIST: .destinationExists
        case ENOTEMPTY: .io("Undo refused: the folder is not empty.")
        case ENOENT: .io("The source or destination parent does not exist. Create the parent folder explicitly first.")
        case ELOOP, ENOTDIR: .io("A path contains a symbolic link or is not a directory. Symbolic links are not allowed for modifications.")
        case EXDEV: .io("Moving between volumes is not supported. Nothing was moved.")
        case EACCES, EPERM: .io("Hira needs additional macOS file access for this location. Open Privacy Settings if the location is protected.")
        default: .io("The filesystem operation failed (code \(errno)). Inspect the transaction and try again.")
        }
    }
}

final class FileDescriptor {
    let raw: Int32
    init(_ raw: Int32) { self.raw = raw }
    deinit { if raw >= 0 { close(raw) } }
}

struct MutationLocations {
    let root: FileDescriptor
    let sourceParent: FileDescriptor?
    let destinationParent: FileDescriptor
    let destinationName: String
}

enum MutationError: LocalizedError {
    case destinationExists, changed, regularFilesOnly, wrongScope, busy, io(String)
    var errorDescription: String? {
        switch self {
        case .destinationExists: "Destination already exists. Overwriting is not available."
        case .changed: "The file or folder changed since this action was prepared. No safe operation can be performed."
        case .regularFilesOnly: "Only regular files (single hard link) and folders are supported. Symbolic links and special files cannot be copied or moved."
        case .wrongScope: "This transaction belongs to a different folder authorisation. Undo is only available within its original session scope."
        case .busy: "Another modification is awaiting confirmation or execution. Finish it first."
        case .io(let message): message
        }
    }
}
