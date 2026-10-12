import CryptoKit
import Darwin
import Foundation

extension FileFingerprint {
    /// Folders are fingerprinted by identity, size, and mtime only; regular files always carry a hash.
    var isDirectory: Bool { sha256 == nil }
}

/// Folder, staged-copy, and cross-volume support. Every write lands on a private staging name first
/// and is published with an exclusive rename; originals are parked in hidden recovery folders, never
/// erased, and every destructive-looking step re-verifies identity immediately beforehand.
extension FileService {
    func sourceFingerprint(parent: Int32, name: String) throws -> FileFingerprint {
        var info = stat()
        guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw failure() }
        if info.st_mode & S_IFMT == S_IFDIR {
            return try fingerprint(directory(parent: parent, name: name), directory: true)
        }
        return try fingerprint(regularFile(parent: parent, name: name))
    }

    /// Copies a file or folder to a private staging name in the destination, verifies it against the
    /// source, then publishes it exclusively. A failed copy never appears at the requested path.
    func copyStaged(sourceParent: Int32, sourceName: String, destinationParent parent: Int32, name: String,
                    prepared: PreparedMutation) throws -> MutationReceipt {
        guard let expected = prepared.sourceFingerprint else { throw MutationError.changed }
        let staging = ".hira-copy-\(UUID().uuidString)"
        let copied = try stage(sourceParent: sourceParent, sourceName: sourceName, expected: expected,
                               destinationParent: parent, staging: staging)
        guard renameatx_np(parent, staging, parent, name, UInt32(RENAME_EXCL)) == 0 else {
            let error = failure()
            discardStaging(parent: parent, name: staging, identity: copied.identity)
            throw error
        }
        return MutationReceipt(prepared: prepared, fingerprint: copied)
    }

    /// Different volume: copy and verify at the destination, publish it, then move the original into a
    /// hidden recovery folder beside it (same volume, so that step is an atomic rename).
    func crossVolumeMove(sourceParent: Int32, sourceName: String, destinationParent parent: Int32, name: String,
                         prepared: PreparedMutation) throws -> MutationReceipt {
        guard let expected = prepared.sourceFingerprint else { throw MutationError.changed }
        let staging = ".hira-copy-\(UUID().uuidString)"
        let copied = try stage(sourceParent: sourceParent, sourceName: sourceName, expected: expected,
                               destinationParent: parent, staging: staging)
        guard renameatx_np(parent, staging, parent, name, UInt32(RENAME_EXCL)) == 0 else {
            let error = failure()
            discardStaging(parent: parent, name: staging, identity: copied.identity)
            throw error
        }
        let recovery = ".hira-recovery-\(UUID().uuidString)"
        do {
            guard try entryIdentity(parent: sourceParent, name: sourceName) == expected.identity else {
                throw MutationError.changed
            }
            guard mkdirat(sourceParent, recovery, 0o700) == 0 else { throw failure() }
            let recoveryFolder = try directory(parent: sourceParent, name: recovery)
            guard renameatx_np(sourceParent, sourceName, recoveryFolder.raw, sourceName, UInt32(RENAME_EXCL)) == 0 else {
                throw failure()
            }
        } catch {
            // The original could not be parked, so it stays in place; withdraw the new copy rather than
            // leave two copies with one silently unaccounted for.
            try? parkInSiblingRecovery(parent: parent, name: name)
            _ = unlinkat(sourceParent, recovery, AT_REMOVEDIR)
            throw MutationError.io("Copied across volumes, but the original could not be set aside, so the move was withdrawn. Your original is unchanged.")
        }
        return MutationReceipt(prepared: prepared, fingerprint: copied, crossVolumeRecovery: recovery)
    }

    func undoCrossVolumeMove(destinationParent parent: Int32, name: String, originalParent: Int32,
                             originalName: String, recovery: String) throws {
        let recoveryFolder = try directory(parent: originalParent, name: recovery)
        var info = stat()
        guard fstatat(recoveryFolder.raw, originalName, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            throw MutationError.io("Undo stopped: the original set aside by Hira is no longer in its recovery folder.")
        }
        // The copy is set aside (not erased) before the original returns to its exact name.
        try parkInSiblingRecovery(parent: parent, name: name)
        guard renameatx_np(recoveryFolder.raw, originalName, originalParent, originalName, UInt32(RENAME_EXCL)) == 0 else {
            throw failure()
        }
        _ = unlinkat(originalParent, recovery, AT_REMOVEDIR)
    }

    /// Moves an item into a new hidden `.hira-recovery-<id>` folder in the same parent (atomic, same volume).
    func parkInSiblingRecovery(parent: Int32, name: String) throws {
        let recovery = ".hira-recovery-\(UUID().uuidString)"
        guard mkdirat(parent, recovery, 0o700) == 0 else { throw failure() }
        let folder = try directory(parent: parent, name: recovery)
        guard renameatx_np(parent, name, folder.raw, name, UInt32(RENAME_EXCL)) == 0 else {
            let error = failure()
            _ = unlinkat(parent, recovery, AT_REMOVEDIR)
            throw error
        }
    }

    // MARK: Staging

    private func stage(sourceParent: Int32, sourceName: String, expected: FileFingerprint,
                       destinationParent parent: Int32, staging: String) throws -> FileFingerprint {
        if !expected.isDirectory {
            let source = try regularFile(parent: sourceParent, name: sourceName)
            let descriptor = openat(parent, staging, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else { throw failure() }
            let temporary = FileDescriptor(descriptor)
            let temporaryIdentity = try identity(descriptor)
            do {
                guard lseek(source.raw, 0, SEEK_SET) >= 0,
                      fcopyfile(source.raw, temporary.raw, nil, copyfile_flags_t(COPYFILE_ALL)) == 0 else { throw failure() }
                let copied = try fingerprint(temporary)
                guard try fingerprint(source) == expected, copied.sha256 == expected.sha256 else { throw MutationError.changed }
                guard fsync(temporary.raw) == 0 else { throw failure() }
                return copied
            } catch {
                discardStaging(parent: parent, name: staging, identity: temporaryIdentity)
                throw error
            }
        }
        // Folder: recursive native copy into staging, then a full tree comparison before publishing.
        let sourcePath = try path(of: sourceParent) + "/" + sourceName
        let stagingPath = try path(of: parent) + "/" + staging
        guard try entryIdentity(parent: sourceParent, name: sourceName) == expected.identity else { throw MutationError.changed }
        let flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_NOFOLLOW)
        guard copyfile(sourcePath, stagingPath, nil, flags) == 0 else {
            let error = failure()
            try? FileManager.default.removeItem(atPath: stagingPath)
            throw error
        }
        let copiedFolder = try directory(parent: parent, name: staging)
        let copiedIdentity = try identity(copiedFolder.raw)
        guard try entryIdentity(parent: sourceParent, name: sourceName) == expected.identity,
              try treeManifest(sourcePath) == treeManifest(stagingPath) else {
            discardStaging(parent: parent, name: staging, identity: copiedIdentity)
            throw MutationError.io("The copied folder did not match the original, so nothing was published.")
        }
        return try fingerprint(copiedFolder, directory: true)
    }

    /// Removes only Hira's own staging item, and only if it is still exactly the item Hira created.
    private func discardStaging(parent: Int32, name: String, identity: FileIdentity) {
        guard name.hasPrefix(".hira-copy-"), (try? entryIdentity(parent: parent, name: name)) == identity else { return }
        if (try? directory(parent: parent, name: name)) != nil {
            if let base = try? path(of: parent) { try? FileManager.default.removeItem(atPath: base + "/" + name) }
        } else {
            _ = unlinkat(parent, name, 0)
        }
    }

    /// Relative path → (kind, size) for every entry, used to prove a folder copy is complete.
    func treeManifest(_ root: String) throws -> [String: Int64] {
        var manifest: [String: Int64] = [:]
        guard let enumerator = FileManager.default.enumerator(atPath: root) else { throw failure() }
        while let relative = enumerator.nextObject() as? String {
            let attributes = try FileManager.default.attributesOfItem(atPath: root + "/" + relative)
            let type = attributes[.type] as? FileAttributeType
            manifest[relative] = type == .typeDirectory ? -1 : (attributes[.size] as? NSNumber)?.int64Value ?? 0
        }
        return manifest
    }

    private func path(of descriptor: Int32) throws -> String {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(descriptor, F_GETPATH, &buffer) != -1 else { throw failure() }
        return String(cString: buffer)
    }
}
