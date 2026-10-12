import XCTest
@testable import Hira

final class WritePermissionTests: XCTestCase {
    private let engine = PermissionEngine()
    private let permission = RuntimePermission(root: URL(fileURLWithPath: "/Users/test/Documents/Hira"))

    func testCreateInsideRootAllowed() throws {
        try engine.authorize(.createFolder(path: "Electrical/Sensors"), permission: permission)
    }
    func testTraversalCreateDenied() {
        XCTAssertThrowsError(try engine.authorize(.createFolder(path: "../../Desktop/Test"), permission: permission))
    }
    func testCopySourceOutsideDenied() {
        XCTAssertThrowsError(try engine.authorize(.copy(source: "../Personal/file.pdf", destination: "file.pdf"), permission: permission))
    }
    func testCopyDestinationOutsideDenied() {
        XCTAssertThrowsError(try engine.authorize(.copy(source: "file.pdf", destination: "/Users/test/Desktop/file.pdf"), permission: permission))
    }
    func testMoveInsideRootAllowed() throws {
        try engine.authorize(.move(source: "Electrical/wiring.pdf", destination: "Archive/wiring.pdf"), permission: permission)
    }
    func testSiblingPrefixDenied() {
        XCTAssertThrowsError(try engine.authorize(.move(source: "file.pdf", destination: "../HiraPrivate/file.pdf"), permission: permission))
    }
    func testMalformedPathsDenied() {
        for path in ["", ".", "..", "/", "~/secret", "a/../b", "a//b", "a/", "a\\b", "a\0b"] {
            XCTAssertThrowsError(try engine.resolveRelative(path, permission: permission), path)
        }
    }
    func testIdenticalSourceAndDestinationDenied() {
        XCTAssertThrowsError(try engine.authorize(.move(source: "file.pdf", destination: "file.pdf"), permission: permission))
    }
}
