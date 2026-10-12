import Foundation

/// Model-proposed arguments; only explicitly supported operations can be represented.
enum FileMutation: Sendable, Codable, Equatable {
    case createFolder(path: String)
    case copy(source: String, destination: String)
    case move(source: String, destination: String)
    case delete(source: String, recoveryID: UUID = UUID())

    var capability: AgentCapability {
        switch self {
        case .createFolder: CapabilityRegistry.createFolder
        case .copy: CapabilityRegistry.copy
        case .move: CapabilityRegistry.move
        case .delete: CapabilityRegistry.delete
        }
    }
    var source: String? {
        switch self { case .createFolder: nil; case .copy(let path, _), .move(let path, _), .delete(let path, _): path }
    }
    var destination: String {
        switch self { case .createFolder(let path), .copy(_, let path), .move(_, let path): path
        case .delete(_, let id): ".hira-recovery/\(id.uuidString)" }
    }
    var isDelete: Bool { if case .delete = self { true } else { false } }
    var summary: String {
        if isDelete { return "\(source!) → Hira recovery (restorable)" }
        return source.map { "\($0) → \(destination)" } ?? destination
    }
}
