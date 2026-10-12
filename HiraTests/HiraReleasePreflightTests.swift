import ApplicationServices
import CoreGraphics
import EventKit
import Foundation
import FoundationModels
import XCTest
@testable import Hira

@MainActor
final class HiraReleasePreflightTests: XCTestCase {
    func testReleasePermissionPrecheck() throws {
        let folder = URL(fileURLWithPath: "/tmp/HiraReleaseAcceptance", isDirectory: true)
        let calendar = EKEventStore.authorizationStatus(for: .event)
        let reminders = EKEventStore.authorizationStatus(for: .reminder)
        let report: [String: String] = [
            "accessibility": AXIsProcessTrusted() ? "Granted" : "Missing",
            "visualControl": CGPreflightScreenCaptureAccess() ? "Granted" : "Missing",
            "calendar": Self.eventKitLabel(calendar),
            "reminders": Self.eventKitLabel(reminders),
            "authorizedTestFolder": FileManager.default.isWritableFile(atPath: folder.path) ? "Available" : "Missing",
            "foundationModel": Self.modelLabel
        ]
        let output = "/tmp/hira-release-preflight.json"
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: URL(fileURLWithPath: output), options: .atomic)
        XCTAssertFalse(report.isEmpty)
    }

    private static func eventKitLabel(_ status: EKAuthorizationStatus) -> String {
        switch status {
        case .fullAccess, .writeOnly: "Granted"
        case .notDetermined, .denied, .restricted: "Missing"
        @unknown default: "Missing"
        }
    }

    private static var modelLabel: String {
        switch SystemLanguageModel.default.availability {
        case .available: "Available"
        case .unavailable: "Unavailable"
        }
    }
}
