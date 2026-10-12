import XCTest
@testable import Hira

final class PermissionEngineTests: XCTestCase {
    private let engine = PermissionEngine()
    private let permission = RuntimePermission(root: URL(fileURLWithPath: "/Users/test/Documents/Hira"))

    func testRootAllowed() throws { try engine.authorize(permission.root, permission: permission) }
    func testChildAllowed() throws { try engine.authorize(permission.root.appendingPathComponent("report.pdf"), permission: permission) }
    func testDeepChildAllowed() throws { try engine.authorize(permission.root.appendingPathComponent("Electrical/Plans/wiring.pdf"), permission: permission) }
    func testSiblingDenied() { denied("/Users/test/Documents/Other/file.pdf") }
    func testParentDenied() { denied("/Users/test/Documents") }
    func testTraversalDenied() { denied("/Users/test/Documents/Hira/../secret") }
    func testSimilarPrefixDenied() { denied("/Users/test/Documents/HiraPrivate/file.pdf") }
    func testNonFileURLDenied() {
        XCTAssertThrowsError(try engine.authorize(URL(string: "https://example.com")!, permission: permission))
    }
    private func denied(_ path: String) {
        XCTAssertThrowsError(try engine.authorize(URL(fileURLWithPath: path), permission: permission))
    }

    func testSymlinkEscapeDenied() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("root")
        let outside = base.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("escape"), withDestinationURL: outside)
        XCTAssertThrowsError(try engine.authorize(root.appendingPathComponent("escape/secret"), permission: RuntimePermission(root: root)))
    }

    func testReplacingRootWithSymlinkDoesNotWidenScope() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("root")
        let outside = base.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let grant = RuntimePermission(root: root)
        try FileManager.default.removeItem(at: root)
        try FileManager.default.createSymbolicLink(at: root, withDestinationURL: outside)
        XCTAssertThrowsError(try engine.authorize(root, permission: grant))
    }
}
