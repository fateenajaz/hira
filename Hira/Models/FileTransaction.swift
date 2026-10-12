import Foundation

struct FileIdentity: Sendable, Codable, Equatable {
    let device: UInt64
    let inode: UInt64
}

struct FileFingerprint: Sendable, Codable, Equatable {
    let identity: FileIdentity
    let size: Int64
    let modifiedSeconds: Int64
    let modifiedNanoseconds: Int64
    let sha256: String?
}

/// Private runtime preparation: source content and parent identities are pinned before approval.
struct PreparedMutation: Sendable, Codable {
    let operation: FileMutation
    let permission: RuntimePermission
    let rootIdentity: FileIdentity
    let sourceParent: FileIdentity?
    var destinationParent: FileIdentity?
    let sourceFingerprint: FileFingerprint?
}

struct FileTransaction: Identifiable, Sendable, Codable {
    enum Status: String, Sendable, Codable { case executing, completed, failed, undoing, undone, interrupted, expired }
    let id: UUID
    let timestamp: Date
    var prepared: PreparedMutation
    var destinationFingerprint: FileFingerprint?
    var status: Status = .completed
    var undoError: String?
    var executionError: String?
    var groupID: UUID?
    /// Cross-volume move only: hidden sibling folder (in the source's parent) holding the original,
    /// so Undo can put it back. Hira never erases the original of a cross-volume move.
    var crossVolumeRecovery: String?
    var canUndo: Bool { status == .completed && destinationFingerprint != nil }
    var operation: FileMutation { prepared.operation }
}

struct MutationReceipt: Sendable {
    let prepared: PreparedMutation
    let fingerprint: FileFingerprint
    var crossVolumeRecovery: String? = nil
}
