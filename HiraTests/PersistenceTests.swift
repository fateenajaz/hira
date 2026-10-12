import XCTest
@testable import Hira

@MainActor
final class PersistenceTests: XCTestCase {
    func testTransactionAndAuditSurviveReload() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("scope")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let storeURL = base.appendingPathComponent("history.store")
        let permission = RuntimePermission(root: root)
        var transactionID: UUID!
        do {
            let store = try RuntimeStore(url: storeURL)
            let manager = TransactionManager(store: store)
            let prepared = try await manager.prepare(.createFolder(path: "Archive"), permission: permission)
            transactionID = try await manager.execute(prepared).id
            let logger = ActivityLogger(store: store)
            logger.record(ActivityEntry(action: AgentAction(capability: CapabilityRegistry.createFolder, query: nil, resource: "scope"), status: .executed, summary: "Archive"))
        }
        let reloaded = try RuntimeStore(url: storeURL)
        let manager = TransactionManager(store: reloaded)
        XCTAssertEqual(manager.transactions.first?.id, transactionID)
        XCTAssertEqual(manager.transactions.first?.prepared.permission.id, permission.id)
        XCTAssertEqual(ActivityLogger(store: reloaded).entries.first?.summary, "Archive")
        _ = try await manager.undo(id: transactionID, permission: permission)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Archive").path))
    }

    func testBookmarkDataAndGrantSurviveReload() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let data = try BookmarkCodec.create(root)
        let resolved = try BookmarkCodec.resolve(data)
        XCTAssertFalse(resolved.stale)
        XCTAssertEqual(PermissionEngine().canonical(resolved.url), PermissionEngine().canonical(root))
        let permission = RuntimePermission(root: root)
        let url = root.appendingPathComponent("history.store")
        do {
            let store = try RuntimeStore(url: url)
            try store.save(FolderBookmark(permission: permission, rootIdentity: FileIdentity(device: 1, inode: 2), data: data), key: "authorised-folder", category: "bookmark")
        }
        let saved = try XCTUnwrap(RuntimeStore(url: url).load(FolderBookmark.self, category: "bookmark").first)
        XCTAssertEqual(saved.data, data)
        XCTAssertEqual(saved.permission.id, permission.id)
    }

    func testInterruptedIntentIsNotReplayedOnReload() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try RuntimeStore(inMemory: true)
        let manager = TransactionManager(store: store)
        let prepared = try await manager.prepare(.createFolder(path: "NeverCreated"), permission: RuntimePermission(root: root))
        let unfinished = FileTransaction(id: UUID(), timestamp: Date(), prepared: prepared, destinationFingerprint: nil, status: .executing)
        try store.save(unfinished, key: "transaction-\(unfinished.id)", category: "transaction")
        let reloaded = TransactionManager(store: store)
        XCTAssertEqual(reloaded.transactions.first?.status, .interrupted)
        XCTAssertFalse(reloaded.transactions.first?.canUndo ?? true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("NeverCreated").path))
    }

    func testInvalidBookmarkRequiresReauthorisation() async throws {
        let store = try RuntimeStore(inMemory: true)
        let permission = RuntimePermission(root: FileManager.default.temporaryDirectory)
        try store.save(FolderBookmark(permission: permission, rootIdentity: FileIdentity(device: 1, inode: 2), data: Data("invalid".utf8)), key: "authorised-folder", category: "bookmark")
        let folders = FolderAccessManager(store: store)
        await folders.restore()
        XCTAssertNil(folders.selectedURL)
        XCTAssertThrowsError(try folders.permission())
        XCTAssertTrue(folders.accessMessage?.contains("Reauthorisation") == true)
    }
}
