import XCTest
@testable import Hira

@MainActor
final class RecoveryTests: XCTestCase {
    func testDeleteAndRestoreAcrossReload() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("scope")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("old-copy.pdf")
        try Data("recover me".utf8).write(to: source)
        let permission = RuntimePermission(root: root)
        let storeURL = base.appendingPathComponent("history.store")
        var id: UUID!
        var recoveryPath = ""
        do {
            let manager = TransactionManager(store: try RuntimeStore(url: storeURL))
            let prepared = try await manager.prepare(.delete(source: "old-copy.pdf"), permission: permission)
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(".hira-recovery").path), "Planning must not even create recovery infrastructure")
            let transaction = try await manager.execute(prepared)
            id = transaction.id
            recoveryPath = transaction.operation.destination
            XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
            XCTAssertEqual(try String(contentsOf: root.appendingPathComponent(recoveryPath), encoding: .utf8), "recover me")
            XCTAssertEqual(transaction.operation.capability.risk, .destructive)
        }
        let manager = TransactionManager(store: try RuntimeStore(url: storeURL))
        XCTAssertEqual(manager.transactions.first?.id, id)
        XCTAssertTrue(manager.transactions.first?.operation.isDelete == true)
        _ = try await manager.undo(id: id, permission: permission)
        XCTAssertEqual(try String(contentsOf: source, encoding: .utf8), "recover me")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(recoveryPath).path))
    }

    func testRestoreCollisionAndChangedRecoveryRefused() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let original = root.appendingPathComponent("file.txt")
        try Data("original".utf8).write(to: original)
        let grant = RuntimePermission(root: root)
        let manager = TransactionManager()
        let prepared = try await manager.prepare(.delete(source: "file.txt"), permission: grant)
        let transaction = try await manager.execute(prepared)
        try Data("new file".utf8).write(to: original)
        do { _ = try await manager.undo(id: transaction.id, permission: grant); XCTFail("Must not overwrite") } catch {}
        XCTAssertEqual(try String(contentsOf: original, encoding: .utf8), "new file")
        try FileManager.default.removeItem(at: original)
        try Data("changed".utf8).write(to: root.appendingPathComponent(transaction.operation.destination))
        do { _ = try await manager.undo(id: transaction.id, permission: grant); XCTFail("Must check hash") } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: original.path))
    }

    func testOutsideDeleteAndRecoveryAccessDenied() throws {
        let grant = RuntimePermission(root: FileManager.default.temporaryDirectory)
        let engine = PermissionEngine()
        for path in ["../private.txt", "/Users/test/private.txt", ".hira-recovery/file"] {
            XCTAssertThrowsError(try engine.authorize(.delete(source: path), permission: grant))
        }
        XCTAssertThrowsError(try engine.authorize(.move(source: ".hira-recovery/file", destination: "file"), permission: grant))
        XCTAssertThrowsError(try engine.authorize(.createFolder(path: ".hira-recovery"), permission: grant))
    }
}
