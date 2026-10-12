import Foundation

enum LocalControlConfiguration {
    static let maximumTreeDepth = 8
    static let maximumElements = 150
    static let maximumFieldCharacters = 500
    static let maximumTextCharacters = 4_000
    static let handleLifetime: TimeInterval = 60
    static let visualObservationLifetime: TimeInterval = 15
    static let maximumVisualDimension = 1_800
    static let maximumOCRItems = 80
    static let visualDirectoryName = "HiraVisualObservations"

    static func visualDirectory(fileManager: FileManager = .default) -> URL {
        fileManager.temporaryDirectory.appendingPathComponent(visualDirectoryName, isDirectory: true)
    }


    static func temporaryDataSize(fileManager: FileManager = .default) -> Int64 {
        let directory = visualDirectory(fileManager: fileManager)
        guard let enumerator = fileManager.enumerator(at: directory, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        while let url = enumerator.nextObject() as? URL {
            if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize { total += Int64(size) }
        }
        return total
    }
}

enum AccessibilityPermissionState: String, Codable, Sendable, Equatable {
    case notGranted
    case requestPending
    case granted
    case unavailable
}

enum VisualPermissionState: String, Codable, Sendable, Equatable {
    case notGranted, requestPending, restartRequired, granted, unavailable
}

struct ControlStatusPayload: Codable, Sendable, Equatable {
    let accessibility: AccessibilityPermissionState
    let visualControl: VisualPermissionState
    let appVersion: String

    var accessibilityGranted: Bool { accessibility == .granted }

    init(accessibility: AccessibilityPermissionState, visualControl: VisualPermissionState = .notGranted,
         appVersion: String) {
        self.accessibility = accessibility
        self.visualControl = visualControl
        self.appVersion = appVersion
    }

    init(accessibilityGranted: Bool, appVersion: String) {
        self.init(accessibility: accessibilityGranted ? .granted : .notGranted, visualControl: .notGranted,
                  appVersion: appVersion)
    }
}

struct NormalizedControlRect: Codable, Sendable, Equatable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    var isValid: Bool {
        x.isFinite && y.isFinite && width.isFinite && height.isFinite &&
        x >= 0 && y >= 0 && width > 0 && height > 0 && x + width <= 1 && y + height <= 1
    }
    var center: (x: Double, y: Double) { (x + width / 2, y + height / 2) }
}

struct VisualCaptureDescriptor: Codable, Sendable, Equatable {
    let sessionID: UUID
    let visualObservationID: UUID
    let axObservationID: UUID
    let processIdentifier: Int32
    let bundleIdentifier: String
    let applicationName: String
    let windowID: UInt32
    let windowTitle: String?
    let windowFrameX: Double
    let windowFrameY: Double
    let windowFrameWidth: Double
    let windowFrameHeight: Double
    let pixelWidth: Int
    let pixelHeight: Int
    let relativeFilename: String
    let timestamp: Date
    let expiresAt: Date
}

struct VisualClickCommand: Codable, Sendable, Equatable {
    let sessionID: UUID
    let visualObservationID: UUID
    let processIdentifier: Int32
    let bundleIdentifier: String
    let windowID: UInt32
    let normalizedBounds: NormalizedControlRect
}

struct ControlElementSummary: Codable, Sendable, Equatable, Identifiable {
    let id: String
    let role: String
    let subrole: String?
    let title: String?
    let elementDescription: String?
    let value: String?
    let enabled: Bool
    let focused: Bool
    let actions: [ControlElementAction]
    let depth: Int
}

enum ControlElementAction: String, Codable, Sendable, Equatable { case press, setText, focus }

struct ControlSnapshot: Codable, Sendable, Equatable {
    let sessionID: UUID
    let observationID: UUID
    let processIdentifier: Int32?
    let applicationName: String
    let bundleIdentifier: String
    let elements: [ControlElementSummary]
    let truncated: Bool
}

enum ControlRequestBody: Codable, Sendable, Equatable {
    case inspect(sessionID: UUID, observationID: UUID, processIdentifier: Int32?, bundleIdentifier: String, applicationName: String)
    case press(sessionID: UUID, observationID: UUID, processIdentifier: Int32?, bundleIdentifier: String, handle: String)
    case setText(sessionID: UUID, observationID: UUID, processIdentifier: Int32?, bundleIdentifier: String, handle: String, value: String)
    case focus(sessionID: UUID, observationID: UUID, processIdentifier: Int32?, bundleIdentifier: String, handle: String)
    case endSession(sessionID: UUID)
}

enum ControlResponseBody: Codable, Sendable, Equatable {
    case snapshot(ControlSnapshot)
    case actionCompleted
    case sessionEnded
    case failure(ControlFailure)
}

struct ControlFailure: Codable, Sendable, Equatable {
    enum Code: String, Codable, Sendable {
        case accessibilityDenied, invalidRequest, protocolMismatch, authenticationFailed
        case duplicateRequest, targetUnavailable, sensitiveTarget, secureElement
        case unknownHandle, expiredHandle, wrongSession, wrongObservation, wrongApplication, wrongProcess
        case disabledElement, unsupported, readOnly, oversizedText, staleElement
        case visualPermissionDenied, visualObservationExpired, wrongWindow, invalidVisualTarget
        case cannotComplete, timedOut, internalFailure
    }
    let code: Code
    let message: String
}
