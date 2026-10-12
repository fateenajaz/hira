import XCTest
@testable import Hira

@MainActor
final class TransactionTests: XCTestCase {
    private var root: URL!
    private var permission: RuntimePermission!
    private var manager: TransactionManager!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("report content".utf8).write(to: root.appendingPathComponent("report.pdf"))
        try Data("wiring content".utf8).write(to: root.appendingPathComponent("wiring.pdf"))
        permission = RuntimePermission(root: root)
        manager = TransactionManager()
    }
    override func tearDown() async throws { try FileManager.default.removeItem(at: root) }

    private func perform(_ operation: FileMutation) async throws -> FileTransaction {
        let prepared = try await manager.prepare(operation, permission: permission)
        return try await manager.execute(prepared)
    }
    private func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path) }
    private func archive() throws { try FileManager.default.createDirectory(at: root.appendingPathComponent("Archive"), withIntermediateDirectories: false) }

    func testNativeTemporaryRootAliasCanBePrepared() async throws {
        // The sandboxed test host can inspect /tmp, but cannot create arbitrary files there.
        // Preparation exercises native ancestor traversal without writing outside its container.
        let grant = RuntimePermission(root: URL(fileURLWithPath: "/tmp"))
        let prepared = try await manager.prepare(.createFolder(path: "HiraNeverCreated-" + UUID().uuidString), permission: grant)
        XCTAssertEqual(prepared.rootIdentity, prepared.destinationParent)
    }

    func testCreateFolderAndUndo() async throws {
        let transaction = try await perform(.createFolder(path: "Archive"))
        XCTAssertTrue(exists("Archive"))
        XCTAssertEqual(manager.transactions.count, 1)
        XCTAssertEqual(transaction.operation.capability.id, "file.createFolder")
        _ = try await manager.undo(id: transaction.id, permission: permission)
        XCTAssertFalse(exists("Archive"))
        XCTAssertEqual(manager.transactions.first?.status, .undone)
    }
    func testCopyAndUndoPreserveOriginal() async throws {
        try archive()
        let transaction = try await perform(.copy(source: "report.pdf", destination: "Archive/report.pdf"))
        XCTAssertTrue(exists("report.pdf"))
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("Archive/report.pdf")), Data("report content".utf8))
        XCTAssertEqual(transaction.destinationFingerprint?.sha256?.count, 64)
        _ = try await manager.undo(id: transaction.id, permission: permission)
        XCTAssertFalse(exists("Archive/report.pdf"))
        XCTAssertTrue(exists("report.pdf"))
    }
    func testMoveAndUndo() async throws {
        try archive()
        let transaction = try await perform(.move(source: "wiring.pdf", destination: "Archive/wiring.pdf"))
        XCTAssertFalse(exists("wiring.pdf"))
        XCTAssertTrue(exists("Archive/wiring.pdf"))
        _ = try await manager.undo(id: transaction.id, permission: permission)
        XCTAssertTrue(exists("wiring.pdf"))
        XCTAssertFalse(exists("Archive/wiring.pdf"))
    }
    func testUndoNonemptyFolderRefused() async throws {
        let transaction = try await perform(.createFolder(path: "Archive"))
        try Data("user data".utf8).write(to: root.appendingPathComponent("Archive/keep.txt"))
        do { _ = try await manager.undo(id: transaction.id, permission: permission); XCTFail("Must refuse") } catch {}
        XCTAssertTrue(exists("Archive/keep.txt"))
        XCTAssertNotNil(manager.transactions.first?.undoError)
        XCTAssertEqual(manager.transactions.first?.status, .completed)
    }
    func testUndoChangedCopyRefused() async throws {
        try archive()
        let transaction = try await perform(.copy(source: "report.pdf", destination: "Archive/report.pdf"))
        try Data("edited content".utf8).write(to: root.appendingPathComponent("Archive/report.pdf"))
        do { _ = try await manager.undo(id: transaction.id, permission: permission); XCTFail("Must refuse") } catch {}
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("Archive/report.pdf"), encoding: .utf8), "edited content")
    }
    func testUndoIdenticalReplacementCopyRefused() async throws {
        let transaction = try await perform(.copy(source: "report.pdf", destination: "copy.pdf"))
        try FileManager.default.moveItem(at: root.appendingPathComponent("copy.pdf"), to: root.appendingPathComponent("old-copy.pdf"))
        try FileManager.default.copyItem(at: root.appendingPathComponent("report.pdf"), to: root.appendingPathComponent("copy.pdf"))
        do { _ = try await manager.undo(id: transaction.id, permission: permission); XCTFail("Must refuse replacement even with identical content") } catch {}
        XCTAssertTrue(exists("copy.pdf"))
    }
    func testUndoChangedMoveRefused() async throws {
        try archive()
        let transaction = try await perform(.move(source: "wiring.pdf", destination: "Archive/wiring.pdf"))
        try Data("user edits".utf8).write(to: root.appendingPathComponent("Archive/wiring.pdf"))
        do { _ = try await manager.undo(id: transaction.id, permission: permission); XCTFail("Must refuse") } catch {}
        XCTAssertFalse(exists("wiring.pdf"))
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("Archive/wiring.pdf"), encoding: .utf8), "user edits")
    }
    func testReplacedDestinationParentRefusedAfterPreparation() async throws {
        try archive()
        let prepared = try await manager.prepare(.copy(source: "report.pdf", destination: "Archive/report.pdf"), permission: permission)
        try FileManager.default.moveItem(at: root.appendingPathComponent("Archive"), to: root.appendingPathComponent("old-archive"))
        try archive()
        do { _ = try await manager.execute(prepared); XCTFail("Must refuse changed parent") } catch {}
        XCTAssertFalse(exists("Archive/report.pdf"))
        XCTAssertFalse(manager.transactions.contains { $0.status == .completed })
    }

    func testUndoMoveRefusesOccupiedOriginal() async throws {
        try archive()
        let transaction = try await perform(.move(source: "wiring.pdf", destination: "Archive/wiring.pdf"))
        try Data("new user file".utf8).write(to: root.appendingPathComponent("wiring.pdf"))
        do { _ = try await manager.undo(id: transaction.id, permission: permission); XCTFail("Must refuse") } catch {}
        XCTAssertTrue(exists("Archive/wiring.pdf"))
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("wiring.pdf"), encoding: .utf8), "new user file")
    }
    func testExistingDestinationAndMissingParentRefused() async throws {
        for operation in [FileMutation.copy(source: "report.pdf", destination: "wiring.pdf"),
                          .move(source: "report.pdf", destination: "Missing/report.pdf"),
                          .createFolder(path: "Missing/Nested")] {
            do { _ = try await perform(operation); XCTFail("Must refuse") } catch {}
        }
        XCTAssertTrue(exists("report.pdf"))
        XCTAssertFalse(manager.transactions.contains { $0.status == .completed })
    }
    func testSourceChangedDuringConfirmationRefused() async throws {
        try archive()
        let prepared = try await manager.prepare(.move(source: "report.pdf", destination: "Archive/report.pdf"), permission: permission)
        try Data("changed while confirming".utf8).write(to: root.appendingPathComponent("report.pdf"))
        do { _ = try await manager.execute(prepared); XCTFail("Must refuse") } catch {}
        XCTAssertTrue(exists("report.pdf"))
        XCTAssertFalse(exists("Archive/report.pdf"))
    }
    func testDestinationAppearingDuringConfirmationNotOverwritten() async throws {
        let prepared = try await manager.prepare(.copy(source: "report.pdf", destination: "copy.pdf"), permission: permission)
        try Data("user data".utf8).write(to: root.appendingPathComponent("copy.pdf"))
        do { _ = try await manager.execute(prepared); XCTFail("Must refuse") } catch {}
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("copy.pdf"), encoding: .utf8), "user data")
    }
    func testUndoDifferentAuthorisationRefused() async throws {
        let transaction = try await perform(.createFolder(path: "Archive"))
        do { _ = try await manager.undo(id: transaction.id, permission: RuntimePermission(root: root)); XCTFail("Must refuse") } catch {}
        XCTAssertTrue(exists("Archive"))
    }
    func testSymlinkParentRefusedEvenInsideRoot() async throws {
        try archive()
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Link"), withDestinationURL: root.appendingPathComponent("Archive"))
        do { _ = try await perform(.copy(source: "report.pdf", destination: "Link/report.pdf")); XCTFail("Must refuse") } catch {}
        XCTAssertFalse(exists("Archive/report.pdf"))
    }
    func testUndoReplacedFolderRefused() async throws {
        let transaction = try await perform(.createFolder(path: "Archive"))
        // Keep the original alive so its inode cannot be reused.
        try FileManager.default.moveItem(at: root.appendingPathComponent("Archive"), to: root.appendingPathComponent("Original"))
        try archive()
        do { _ = try await manager.undo(id: transaction.id, permission: permission); XCTFail("Must refuse") } catch {}
        XCTAssertTrue(exists("Archive"))
    }
}
