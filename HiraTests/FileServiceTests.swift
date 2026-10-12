import XCTest
@testable import Hira

final class FileServiceTests: XCTestCase {
    func testAcceptanceFixtureAndCaseInsensitiveRecursiveSearch() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = FileService()
        let permission = RuntimePermission(root: root)
        let list = try await files.listFiles(permission: permission)
        XCTAssertEqual(list.items.count, 4)
        let pdfs = try await files.searchFiles(permission: permission, query: "PDF")
        XCTAssertEqual(Set(pdfs.items.map(\.filename)), ["report.pdf", "wiring.pdf"])
        let wiring = try await files.searchFiles(permission: permission, query: "wiring")
        XCTAssertEqual(wiring.items.map(\.filename), ["wiring.pdf"])
        let naturalLanguage = try await files.searchFiles(permission: permission, query: "wiring PDF")
        XCTAssertEqual(naturalLanguage.items.map(\.filename), ["wiring.pdf"])
        let swift = try await files.searchFiles(permission: permission, query: ".swift")
        XCTAssertEqual(swift.items.map(\.filename), ["main.swift"])
        try Data().write(to: root.appendingPathComponent("pdf-viewer.js"))
        let exactPDFs = try await files.searchFiles(permission: permission, query: ".pdf")
        XCTAssertEqual(Set(exactPDFs.items.map(\.filename)), ["report.pdf", "wiring.pdf"])
        let sub = root.appendingPathComponent("Electrical")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try Data().write(to: sub.appendingPathComponent("WIRING.PDF"))
        let recursive = try await files.searchFiles(permission: permission, query: ".pdf")
        XCTAssertEqual(recursive.totalMatchCount, 3)
        XCTAssertTrue(recursive.items.contains { $0.relativePath == "Electrical/WIRING.PDF" })
        XCTAssertFalse(recursive.items.contains { $0.relativePath.hasPrefix("/") })
    }

    func testLimitsAndSymlinks() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        for index in 0..<110 { try Data().write(to: root.appendingPathComponent("\(index).pdf")) }
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link.pdf"), withDestinationURL: root.appendingPathComponent("report.pdf"))
        let result = try await FileService().searchFiles(permission: RuntimePermission(root: root), query: "pdf")
        XCTAssertEqual(result.items.count, 100)
        XCTAssertEqual(result.totalMatchCount, 112)
        XCTAssertTrue(result.truncated)
        XCTAssertEqual(result.skippedCount, 1)
        XCTAssertFalse(result.items.contains { $0.filename == "link.pdf" })
    }

    @MainActor func testNoPermissionIsDeniedAndAudited() async {
        let logger = ActivityLogger()
        let runtime = HiraRuntime(folders: FolderAccessManager(), logger: logger)
        let output = await runtime.execute(.search(query: "secret"))
        XCTAssertTrue(output.contains("denied"))
        XCTAssertEqual(logger.entries.count, 1)
        XCTAssertEqual(logger.entries.first?.status, .denied)
        XCTAssertEqual(logger.entries.first?.action.capability.id, "file.search")
        XCTAssertEqual(CapabilityRegistry.all.map(\.id), ["file.list", "file.search", "file.createFolder", "file.copy", "file.move", "file.rename", "file.organize", "file.delete", "photos.findDuplicates", "photos.findSimilar", "photos.deleteAssets", "calendar.findEvents", "calendar.createEvent", "calendar.updateEvent", "calendar.deleteEvent", "reminders.find", "reminders.create", "reminders.update", "reminders.complete", "reminders.delete", "productivity.plan", "app.getRunning", "app.getFrontmost", "app.resolve", "app.launch", "app.activate", "app.openFile", "app.openURL", "shortcut.listRegistered", "shortcut.run", "ui.inspect", "ui.press", "ui.setText", "ui.focus", "ui.visual.inspect", "ui.visual.click", "ui.performTask"])
    }

    private func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for name in ["report.pdf", "wiring.pdf", "notes.txt", "main.swift"] {
            try Data().write(to: root.appendingPathComponent(name))
        }
        return root
    }
}
