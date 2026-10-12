import Foundation
import XCTest
@testable import Hira

final class LocalControlBoundaryTests: XCTestCase {
    func testVisualTargetMustBeFinitePositiveAndWindowRelative() {
        XCTAssertTrue(NormalizedControlRect(x: 0.2, y: 0.3, width: 0.1, height: 0.1).isValid)
        XCTAssertFalse(NormalizedControlRect(x: -0.1, y: 0.3, width: 0.1, height: 0.1).isValid)
        XCTAssertFalse(NormalizedControlRect(x: 0.9, y: 0.3, width: 0.2, height: 0.1).isValid)
        XCTAssertFalse(NormalizedControlRect(x: 0.2, y: 0.3, width: .infinity, height: 0.1).isValid)
    }

    func testControlBoundsRemainTight() {
        XCTAssertEqual(LocalControlConfiguration.maximumElements, 150)
        XCTAssertEqual(LocalControlConfiguration.maximumTreeDepth, 8)
        XCTAssertEqual(LocalControlConfiguration.maximumTextCharacters, 4_000)
        XCTAssertEqual(LocalControlConfiguration.maximumVisualDimension, 1_800)
        XCTAssertEqual(LocalControlConfiguration.visualObservationLifetime, 15)
    }

    func testTemporaryVisualStoreRejectsTraversalAndAbsolutePaths() {
        XCTAssertThrowsError(try VisualObservationFileStore.resolve(relativePath: "HiraVisualObservations/../secret.png"))
        XCTAssertThrowsError(try VisualObservationFileStore.resolve(relativePath: "/tmp/capture.png"))
        XCTAssertNoThrow(try VisualObservationFileStore.resolve(
            relativePath: "HiraVisualObservations/visual-test.png"))
    }

    func testVisualClickCommandCarriesOnlyScopedNormalizedTarget() {
        let session = UUID(), observation = UUID()
        let command = VisualClickCommand(sessionID: session, visualObservationID: observation,
            processIdentifier: 42, bundleIdentifier: "com.example.Canvas", windowID: 9,
            normalizedBounds: NormalizedControlRect(x: 0.2, y: 0.3, width: 0.1, height: 0.1))
        XCTAssertEqual(command.sessionID, session)
        XCTAssertEqual(command.visualObservationID, observation)
        XCTAssertTrue(command.normalizedBounds.isValid)
    }
}
