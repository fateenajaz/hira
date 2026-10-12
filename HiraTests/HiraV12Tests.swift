import XCTest
@testable import Hira

final class HiraV12FilesystemTests: XCTestCase {
    @MainActor
    func testFreshInstallDefaultsToUniversalAndNeedsNoSelectedRoot() throws {
        let suite = "HiraV12Fresh-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = HiraSettings(defaults: defaults)
        XCTAssertEqual(settings.filesystemAccessMode, .universal)
        let folders = FolderAccessManager(settings: settings)
        XCTAssertEqual(try folders.permission().mode, .universal)
        XCTAssertEqual(folders.selectedURL, FileManager.default.homeDirectoryForCurrentUser)
    }

    func testUniversalReadsAndWritesNormalUserPath() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try Data("hello".utf8).write(to: base.appendingPathComponent("readme.txt"))
        let permission = RuntimePermission.universal(home: base)
        let files = FileService()
        let result = try await files.searchFiles(permission: permission, query: ".txt")
        XCTAssertEqual(result.items.map(\.filename), ["readme.txt"])

        let destination = base.appendingPathComponent("Created").path
        let prepared = try await files.prepare(.createFolder(path: destination), permission: permission)
        _ = try await files.perform(prepared)
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination))
    }

    func testRestrictedAllowsInsideAndBlocksOutside() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = base.appendingPathComponent("root")
        let outside = base.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let permission = RuntimePermission(root: root)
        XCTAssertNoThrow(try PermissionEngine().authorize(root.appendingPathComponent("ok"), permission: permission))
        XCTAssertThrowsError(try PermissionEngine().authorize(outside, permission: permission))
    }

    @MainActor
    func testModeSwitchAppliesImmediately() throws {
        let suite = "HiraV12Switch-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = HiraSettings(defaults: defaults)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let restricted = RuntimePermission(root: root)
        let folders = FolderAccessManager(settings: settings, initialRestrictedPermissions: [restricted])
        XCTAssertEqual(try folders.permission().mode, .universal)
        settings.filesystemAccessMode = .restricted
        XCTAssertEqual(try folders.permission().root, restricted.root)
        settings.filesystemAccessMode = .universal
        XCTAssertEqual(try folders.permission().mode, .universal)
    }

    func testTraversalAndProtectedSystemMutationRemainBlocked() throws {
        let permission = RuntimePermission.universal()
        XCTAssertThrowsError(try PermissionEngine().resolveRelative("Documents/../secret", permission: permission))
        XCTAssertThrowsError(try PermissionEngine().authorize(.createFolder(path: "/System/Hira"), permission: permission))
        XCTAssertThrowsError(try PermissionEngine().authorize(.createFolder(path: "/usr/bin/Hira"), permission: permission))
    }
}

final class HiraV12SettingsTests: XCTestCase {
    @MainActor
    func testTypedSettingsPersist() throws {
        let suite = "HiraV12Settings-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var settings: HiraSettings? = HiraSettings(defaults: defaults)
        settings?.filesystemAccessMode = .restricted
        settings?.globalShortcut = GlobalShortcut(modifier: .control)
        settings?.visualFallbackEnabled = false
        settings?.historyEnabled = false
        settings?.appearance = .dark
        settings = nil
        let restored = HiraSettings(defaults: defaults)
        XCTAssertEqual(restored.filesystemAccessMode, .restricted)
        XCTAssertEqual(restored.globalShortcut.modifier, .control)
        XCTAssertFalse(restored.visualFallbackEnabled)
        XCTAssertFalse(restored.historyEnabled)
        XCTAssertEqual(restored.appearance, .dark)
        XCTAssertEqual(GlobalShortcutManager.shared.requestedShortcut?.modifier, .control)
    }

    func testCommandWindowStateModel() {
        XCTAssertEqual(CommandWindowState.resolve(isPreparing: false, status: nil, hasError: false), .idle)
        XCTAssertEqual(CommandWindowState.resolve(isPreparing: true, status: nil, hasError: false), .planning)
        XCTAssertEqual(CommandWindowState.resolve(isPreparing: false, status: .awaitingApproval, hasError: false), .review)
        XCTAssertEqual(CommandWindowState.resolve(isPreparing: false, status: .running, hasError: false), .running)
        XCTAssertEqual(CommandWindowState.resolve(isPreparing: false, status: .awaitingHighRiskApproval, hasError: false), .highRisk)
        XCTAssertEqual(CommandWindowState.resolve(isPreparing: false, status: .completed, hasError: false), .completed)
        XCTAssertEqual(CommandWindowState.resolve(isPreparing: false, status: .failed, hasError: false), .failed)
        XCTAssertEqual(CommandWindowState.resolve(isPreparing: false, status: .cancelled, hasError: false), .cancelled)
    }
}
