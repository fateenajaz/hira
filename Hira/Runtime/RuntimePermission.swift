import Foundation

/// Captures the canonical scope once; later symlink changes cannot widen it.
struct RuntimePermission: Sendable, Codable {
    var id = UUID()
    let root: URL
    let mode: FilesystemAccessMode
    let searchRoot: URL
    /// Hira-owned storage for reversible file removals. Keeping this separate from `searchRoot`
    /// lets tests and restricted grants use an isolated store without changing path resolution.
    let recoveryRoot: URL

    init(root: URL, mode: FilesystemAccessMode = .restricted, searchRoot: URL? = nil,
         recoveryRoot: URL? = nil) {
        self.root = PermissionEngine().canonical(root)
        self.mode = mode
        self.searchRoot = PermissionEngine().canonical(searchRoot ?? root)
        self.recoveryRoot = PermissionEngine().canonical(recoveryRoot
            ?? root.appendingPathComponent(".hira-recovery", isDirectory: true))
    }

    /// Universal scope is identical on every launch, so it carries one stable identity. Transactions
    /// recorded under it stay undoable after Hira restarts; Restricted grants keep per-bookmark IDs.
    static let universalID = UUID(uuidString: "6F1D2C1B-5A3E-4B8F-9C1D-2E4F6A8B0C13")!

    static func universal(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                          recoveryRoot: URL? = nil) -> RuntimePermission {
        let isolatedRoot: URL
        if let recoveryRoot {
            isolatedRoot = recoveryRoot
        } else if let override = ProcessInfo.processInfo.environment["HIRA_RECOVERY_ROOT"] {
            isolatedRoot = URL(fileURLWithPath: override, isDirectory: true)
        } else if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
                    || ProcessInfo.processInfo.environment["XCTestBundlePath"] != nil {
            isolatedRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent(".hira-recovery-tests-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        } else {
            isolatedRoot = home.appendingPathComponent(".hira-recovery", isDirectory: true)
        }
        var permission = RuntimePermission(root: URL(fileURLWithPath: "/", isDirectory: true), mode: .universal,
                                           searchRoot: home, recoveryRoot: isolatedRoot)
        permission.id = universalID
        return permission
    }

    private enum CodingKeys: String, CodingKey { case id, root, mode, searchRoot, recoveryRoot }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        root = try container.decode(URL.self, forKey: .root)
        mode = try container.decodeIfPresent(FilesystemAccessMode.self, forKey: .mode) ?? .restricted
        searchRoot = try container.decodeIfPresent(URL.self, forKey: .searchRoot) ?? root
        recoveryRoot = try container.decodeIfPresent(URL.self, forKey: .recoveryRoot)
            ?? (mode == .universal ? searchRoot : root).appendingPathComponent(".hira-recovery", isDirectory: true)
    }
}

@MainActor
protocol FolderPermissionProviding: AnyObject {
    var selectedURL: URL? { get }
    func permission() throws -> RuntimePermission
}
