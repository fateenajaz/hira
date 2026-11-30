import CoreGraphics
import Foundation
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

protocol ScreenCapturePermissionProviding: AnyObject {
    var state: VisualPermissionState { get }
    func request() -> VisualPermissionState
    func refresh() -> VisualPermissionState
}

final class SystemScreenCapturePermissionProvider: ScreenCapturePermissionProviding {
    private(set) var state: VisualPermissionState

    init() {
        state = CGPreflightScreenCaptureAccess() ? .granted : .notGranted
    }

    func request() -> VisualPermissionState {
        guard state != .granted else { return state }
        state = .requestPending
        let accepted = CGRequestScreenCaptureAccess()
        if CGPreflightScreenCaptureAccess() { state = .granted }
        else { state = accepted ? .restartRequired : .notGranted }
        return state
    }

    func refresh() -> VisualPermissionState {
        state = CGPreflightScreenCaptureAccess() ? .granted : (state == .restartRequired ? .restartRequired : .notGranted)
        return state
    }
}

enum VisualControlServiceError: LocalizedError {
    case permissionDenied, targetUnavailable, wrongProcess, sensitiveTarget, invalidTarget
    case expired, staleWindow, imageEncoding, temporaryStorage

    var errorDescription: String? {
        switch self {
        case .permissionDenied: "Screen access is required for Visual Control."
        case .targetUnavailable: "No capturable window belongs to the authorised target application."
        case .wrongProcess: "The resolved window belongs to a different process."
        case .sensitiveTarget: "Visual Control is unavailable for sensitive or security applications."
        case .invalidTarget: "The visual target was outside the captured window."
        case .expired: "The visual observation expired; capture fresh state."
        case .staleWindow: "The target window changed substantially; capture fresh state."
        case .imageEncoding: "The target-window screenshot could not be encoded."
        case .temporaryStorage: "Temporary Visual Control storage is unavailable."
        }
    }
}

@MainActor
final class VisualCaptureService {
    private struct Record {
        let descriptor: VisualCaptureDescriptor
        let fileURL: URL
    }

    private let permission: any ScreenCapturePermissionProviding
    private let fileManager: FileManager
    private let actionAdapter: any VisualActionAdapting
    private let now: () -> Date
    private var records: [UUID: Record] = [:]

    init(permission: any ScreenCapturePermissionProviding,
         fileManager: FileManager = .default,
         actionAdapter: any VisualActionAdapting = SystemVisualActionAdapter(),
         now: @escaping () -> Date = Date.init) {
        self.permission = permission
        self.fileManager = fileManager
        self.actionAdapter = actionAdapter
        self.now = now
        try? cleanupAbandonedFiles()
    }

    func capture(sessionID: UUID, visualObservationID: UUID, axObservationID: UUID,
                 processIdentifier: Int32, bundleIdentifier: String,
                 applicationName: String) async throws -> VisualCaptureDescriptor {
        guard permission.refresh() == .granted else { throw VisualControlServiceError.permissionDenied }
        guard !Self.isSensitive(bundleIdentifier: bundleIdentifier, applicationName: applicationName) else {
            throw VisualControlServiceError.sensitiveTarget
        }
        let window = try await resolveWindow(processIdentifier: processIdentifier,
                                             bundleIdentifier: bundleIdentifier)
        let source = window.frame.size
        guard source.width > 0, source.height > 0 else { throw VisualControlServiceError.targetUnavailable }
        let scale = min(1, CGFloat(LocalControlConfiguration.maximumVisualDimension) / max(source.width, source.height))
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int((source.width * scale).rounded()))
        configuration.height = max(1, Int((source.height * scale).rounded()))
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        let directory = try visualDirectory()
        let filename = "visual-\(sessionID.uuidString.lowercased())-\(visualObservationID.uuidString.lowercased()).png"
        let url = directory.appendingPathComponent(filename, isDirectory: false)
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw VisualControlServiceError.imageEncoding
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw VisualControlServiceError.imageEncoding }
        let timestamp = now()
        let descriptor = VisualCaptureDescriptor(sessionID: sessionID, visualObservationID: visualObservationID,
            axObservationID: axObservationID, processIdentifier: processIdentifier,
            bundleIdentifier: bundleIdentifier, applicationName: String(applicationName.prefix(200)),
            windowID: window.windowID, windowTitle: window.title.map { String($0.prefix(200)) },
            windowFrameX: window.frame.origin.x, windowFrameY: window.frame.origin.y,
            windowFrameWidth: window.frame.width, windowFrameHeight: window.frame.height,
            pixelWidth: image.width, pixelHeight: image.height,
            relativeFilename: "\(LocalControlConfiguration.visualDirectoryName)/\(filename)",
            timestamp: timestamp,
            expiresAt: timestamp.addingTimeInterval(LocalControlConfiguration.visualObservationLifetime))
        records[visualObservationID] = Record(descriptor: descriptor, fileURL: url)
        return descriptor
    }

    func primaryClick(_ command: VisualClickCommand) async throws {
        guard command.normalizedBounds.isValid else { throw VisualControlServiceError.invalidTarget }
        guard let record = records[command.visualObservationID],
              record.descriptor.sessionID == command.sessionID,
              record.descriptor.processIdentifier == command.processIdentifier,
              record.descriptor.bundleIdentifier == command.bundleIdentifier,
              record.descriptor.windowID == command.windowID else { throw VisualControlServiceError.invalidTarget }
        guard record.descriptor.expiresAt > now() else {
            discard(sessionID: command.sessionID, observationID: command.visualObservationID)
            throw VisualControlServiceError.expired
        }
        let window = try await resolveWindow(processIdentifier: command.processIdentifier,
                                             bundleIdentifier: command.bundleIdentifier,
                                             preferredWindowID: command.windowID)
        let old = CGSize(width: record.descriptor.windowFrameWidth, height: record.descriptor.windowFrameHeight)
        let widthDelta = abs(window.frame.width - old.width) / max(old.width, 1)
        let heightDelta = abs(window.frame.height - old.height) / max(old.height, 1)
        guard widthDelta <= 0.15, heightDelta <= 0.15 else { throw VisualControlServiceError.staleWindow }
        let center = command.normalizedBounds.center
        let point = CGPoint(x: window.frame.minX + window.frame.width * center.x,
                            y: window.frame.minY + window.frame.height * center.y)
        guard window.frame.contains(point) else { throw VisualControlServiceError.invalidTarget }
        try actionAdapter.primaryClick(at: point)
        discard(sessionID: command.sessionID, observationID: command.visualObservationID)
    }

    func discard(sessionID: UUID, observationID: UUID) {
        guard let record = records[observationID], record.descriptor.sessionID == sessionID else { return }
        try? fileManager.removeItem(at: record.fileURL)
        records.removeValue(forKey: observationID)
    }

    func endSession(_ sessionID: UUID) {
        for (id, record) in records where record.descriptor.sessionID == sessionID {
            try? fileManager.removeItem(at: record.fileURL)
            records.removeValue(forKey: id)
        }
    }

    private func resolveWindow(processIdentifier: Int32, bundleIdentifier: String,
                               preferredWindowID: UInt32? = nil) async throws -> SCWindow {
        let content = try await SCShareableContent.current
        let candidates = content.windows.filter {
            $0.owningApplication?.processID == processIdentifier &&
            $0.owningApplication?.bundleIdentifier == bundleIdentifier &&
            ($0.isOnScreen || $0.isActive) && $0.windowLayer == 0 &&
            $0.frame.width >= 80 && $0.frame.height >= 80
        }
        if let preferredWindowID,
           let window = candidates.first(where: { $0.windowID == preferredWindowID }) { return window }
        guard preferredWindowID == nil else { throw VisualControlServiceError.staleWindow }
        let order = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let frontmost = order.lazy.compactMap { $0[kCGWindowNumber as String] as? UInt32 }
            .compactMap { id in candidates.first { $0.windowID == id } }.first
        guard let window = frontmost ?? candidates.first(where: { $0.isActive }) ?? candidates.first else {
            throw VisualControlServiceError.targetUnavailable
        }
        guard window.owningApplication?.processID == processIdentifier else {
            throw VisualControlServiceError.wrongProcess
        }
        return window
    }

    private func visualDirectory() throws -> URL {
        let directory = LocalControlConfiguration.visualDirectory(fileManager: fileManager)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
        return directory
    }

    private func cleanupAbandonedFiles() throws {
        let directory = try visualDirectory()
        let cutoff = now().addingTimeInterval(-60 * 60)
        for url in try fileManager.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) {
            guard url.pathExtension == "png",
                  (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast < cutoff else { continue }
            try? fileManager.removeItem(at: url)
        }
    }

    private static func isSensitive(bundleIdentifier: String, applicationName: String) -> Bool {
        let value = "\(bundleIdentifier) \(applicationName)".lowercased()
        return ["securityagent", "coreauth", "authorizationhost", "keychain", "password manager",
                "1password", "bitwarden", "keepass", "privacy & security", "system settings"]
            .contains(where: value.contains)
    }
}
