import AppKit
import Foundation
import Observation
import os

@MainActor @Observable
final class ControlRuntime {
    private struct ElementRecord {
        let sessionID: UUID
        let observationID: UUID
        let processIdentifier: Int32?
        let applicationName: String
        let bundleIdentifier: String
        let role: String
        let title: String
        let actions: [ControlElementAction]
    }

    private let localControl: any LocalControlServing
    private let logger: ActivityLogger
    private let monitor: PerformanceMonitor
    private let vision: any VisionTextAdapting
    private let log = OSLog(subsystem: "com.fateen.Hira", category: "control")
    private var elements: [String: ElementRecord] = [:]
    private var decision: CheckedContinuation<Bool, Never>?
    private var visualTargets: [UUID: VisualTarget] = [:]

    private(set) var localControlState: LocalControlState = .unavailable
    private(set) var accessibilityState: AccessibilityPermissionState = .unavailable
    private(set) var visualPermissionState: VisualPermissionState = .unavailable
    var accessibilityGranted: Bool { accessibilityState == .granted }
    var visualControlReady: Bool { visualPermissionState == .granted }
    private(set) var pendingInspection: UIInspectionRequest?
    private(set) var activeApplicationName: String?
    private(set) var lastSnapshotTruncated = false
    private(set) var errorMessage: String?

    init(localControl: (any LocalControlServing)? = nil,
         logger: ActivityLogger,
         vision: any VisionTextAdapting = LocalVisionTextAdapter(),
         monitor: PerformanceMonitor = .shared) {
        self.localControl = localControl ?? LocalControlRuntime()
        self.logger = logger
        self.vision = vision
        self.monitor = monitor
        apply(self.localControl.status())
    }

    func refreshStatus() async {
        apply(localControl.refreshPermissionState())
    }

    func inspect(application: ApplicationItem) async -> String {
        guard application.isRunning else { return "UI inspection rejected: the application is not running." }
        let sessionID = UUID()
        let request = UIInspectionRequest(id: sessionID, applicationName: application.displayName,
                                          bundleIdentifier: application.bundleIdentifier)
        let approved = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(returning: false); return }
                decision = continuation
                pendingInspection = request
            }
        } onCancel: { Task { @MainActor in self.resolveInspection(id: sessionID, approved: false) } }
        guard approved else { return "UI inspection cancelled. No accessibility data was read." }
        do {
            let observation = try await observe(application: application, sessionID: sessionID)
            logger.record(ActivityEntry(action: AgentAction(capability: CapabilityRegistry.inspectUI, query: nil,
                resource: observation.targetApplication), status: .allowed,
                summary: "UI inspected on demand: \(observation.elements.count) elements\(observation.truncated ? ", truncated" : "")."))
            return observation.compactDescription()
        } catch {
            errorMessage = error.localizedDescription
            return "UI inspection failed: \(error.localizedDescription)"
        }
    }

    func resolveInspection(id: UUID, approved: Bool) {
        guard pendingInspection?.id == id, let decision else { return }
        self.decision = nil
        pendingInspection = nil
        decision.resume(returning: approved)
    }
    func cancelInspection() { if let id = pendingInspection?.id { resolveInspection(id: id, approved: false) } }

    func observe(application: ApplicationItem, sessionID: UUID) async throws -> UIObservation {
        guard application.isRunning else { throw ControlRuntimeError.targetUnavailable }
        let observationID = UUID()
        let snapshot = try await monitor.measure(.control, operation: "ui_observation") {
            try localControl.inspect(sessionID: sessionID, observationID: observationID,
                processIdentifier: application.processIdentifier,
                bundleIdentifier: application.bundleIdentifier, applicationName: application.displayName)
        }
        guard snapshot.sessionID == sessionID, snapshot.observationID == observationID,
              snapshot.processIdentifier == application.processIdentifier,
              snapshot.bundleIdentifier == application.bundleIdentifier else {
            throw ControlRuntimeError.targetMismatch
        }
        elements.removeAll(keepingCapacity: true)
        let observed = snapshot.elements.map { item in
            elements[item.id] = ElementRecord(sessionID: snapshot.sessionID, observationID: snapshot.observationID,
                processIdentifier: snapshot.processIdentifier,
                applicationName: snapshot.applicationName, bundleIdentifier: snapshot.bundleIdentifier,
                role: item.role, title: item.title ?? item.elementDescription ?? item.role, actions: item.actions)
            return UIObservedElement(id: item.id, role: item.role, subrole: item.subrole, title: item.title,
                elementDescription: item.elementDescription, value: item.value, enabled: item.enabled,
                focused: item.focused, actions: item.actions, depth: item.depth)
        }
        activeApplicationName = snapshot.applicationName
        lastSnapshotTruncated = snapshot.truncated
        localControlState = .ready
        accessibilityState = .granted
        let windowTitle = observed.first(where: { $0.role == "AXWindow" })?.semanticName
        let focused = observed.first(where: \.focused).map { "\($0.role): \($0.semanticName)" }
        return UIObservation(id: snapshot.observationID, taskID: snapshot.sessionID,
            targetApplication: snapshot.applicationName, bundleIdentifier: snapshot.bundleIdentifier,
            processIdentifier: snapshot.processIdentifier,
            windowTitle: windowTitle, focusedElementSummary: focused, elements: observed,
            truncated: snapshot.truncated, timestamp: Date())
    }

    func action(handle: String, kind: UIControlActionDescriptor.Kind, text: String? = nil) throws -> UIControlActionDescriptor {
        guard let record = elements[handle] else { throw ControlRuntimeError.unknownHandle }
        let expected: ControlElementAction = switch kind { case .press: .press; case .setText: .setText; case .focus: .focus }
        guard record.actions.contains(expected) else { throw ControlRuntimeError.unsupported }
        if let text, text.count > LocalControlConfiguration.maximumTextCharacters { throw ControlRuntimeError.oversizedText }
        return UIControlActionDescriptor(kind: kind, sessionID: record.sessionID, observationID: record.observationID,
            processIdentifier: record.processIdentifier, handle: handle,
            applicationName: record.applicationName, bundleIdentifier: record.bundleIdentifier,
            role: record.role, controlTitle: record.title, text: text)
    }

    func perform(_ action: UIControlActionDescriptor) async throws {
        guard !action.handle.isEmpty else { throw ControlRuntimeError.unknownHandle }
        try await monitor.measure(.control, operation: "ui_action") {
            switch action.kind {
            case .press:
                try localControl.press(sessionID: action.sessionID, observationID: action.observationID,
                    processIdentifier: action.processIdentifier, bundleIdentifier: action.bundleIdentifier,
                    handle: action.handle)
            case .setText:
                try localControl.setText(action.text ?? "", sessionID: action.sessionID,
                    observationID: action.observationID, processIdentifier: action.processIdentifier,
                    bundleIdentifier: action.bundleIdentifier, handle: action.handle)
            case .focus:
                try localControl.focus(sessionID: action.sessionID, observationID: action.observationID,
                    processIdentifier: action.processIdentifier, bundleIdentifier: action.bundleIdentifier,
                    handle: action.handle)
            }
        }
        let capability = switch action.kind {
        case .press: CapabilityRegistry.pressUI
        case .setText: CapabilityRegistry.setTextUI
        case .focus: CapabilityRegistry.focusUI
        }
        logger.record(ActivityEntry(action: AgentAction(capability: capability,
            query: nil, resource: action.applicationName), status: .executed, summary: action.historyRepresentation.summary))
    }

    func captureVisual(application: ApplicationItem, sessionID: UUID,
                       axObservationID: UUID) async throws -> VisualObservation {
        guard visualControlReady else { throw ControlRuntimeError.visualPermissionRequired }
        guard let processIdentifier = application.processIdentifier else {
            throw ControlRuntimeError.targetUnavailable
        }
        let visualID = UUID()
        let descriptor = try await monitor.measure(.control, operation: "visual_capture") {
            try await localControl.capture(sessionID: sessionID,
                visualObservationID: visualID, axObservationID: axObservationID,
                processIdentifier: processIdentifier, bundleIdentifier: application.bundleIdentifier,
                applicationName: application.displayName)
        }
        guard descriptor.sessionID == sessionID, descriptor.visualObservationID == visualID,
              descriptor.axObservationID == axObservationID,
              descriptor.processIdentifier == processIdentifier,
              descriptor.bundleIdentifier == application.bundleIdentifier,
              descriptor.pixelWidth > 0, descriptor.pixelHeight > 0,
              max(descriptor.pixelWidth, descriptor.pixelHeight) <= LocalControlConfiguration.maximumVisualDimension else {
            localControl.discardVisual(sessionID: sessionID, observationID: visualID)
            throw ControlRuntimeError.targetMismatch
        }
        let imageURL: URL
        do { imageURL = try VisualObservationFileStore.resolve(relativePath: descriptor.relativeFilename) }
        catch {
            localControl.discardVisual(sessionID: sessionID, observationID: visualID)
            throw error
        }
        let ocr: (items: [VisualOCRItem], truncated: Bool)
        do { ocr = try await monitor.measure(.control, operation: "visual_ocr") { try await vision.recognizeText(in: imageURL) } }
        catch { ocr = ([], false) }
        let observation = VisualObservation(id: descriptor.visualObservationID, taskID: descriptor.sessionID,
            axObservationID: descriptor.axObservationID, targetApplication: descriptor.applicationName,
            bundleIdentifier: descriptor.bundleIdentifier, processIdentifier: descriptor.processIdentifier,
            windowID: descriptor.windowID, windowTitle: descriptor.windowTitle,
            pixelWidth: descriptor.pixelWidth, pixelHeight: descriptor.pixelHeight, imageURL: imageURL,
            ocrItems: Array(ocr.items.prefix(LocalControlConfiguration.maximumOCRItems)),
            ocrTruncated: ocr.truncated, timestamp: descriptor.timestamp, expiresAt: descriptor.expiresAt)
        logger.record(ActivityEntry(action: AgentAction(capability: CapabilityRegistry.inspectVisualUI,
            query: nil, resource: descriptor.applicationName), status: .allowed,
            summary: "Visual UI Inspection · \(descriptor.applicationName)"))
        return observation
    }

    func registerVisualTarget(_ proposal: VisualTargetProposal, observation: VisualObservation) throws -> VisualTarget {
        guard proposal.observationID == observation.id, !observation.isExpired,
              proposal.bounds.isValid else { throw ControlRuntimeError.staleVisualObservation }
        let target = VisualTarget(id: UUID(), taskID: observation.taskID, observationID: observation.id,
            bundleIdentifier: observation.bundleIdentifier, processIdentifier: observation.processIdentifier,
            windowID: observation.windowID, bounds: proposal.bounds,
            description: String(proposal.description.prefix(240)),
            associatedText: proposal.associatedText.map { String($0.prefix(160)) },
            confidence: proposal.confidence)
        visualTargets = visualTargets.filter { $0.value.taskID != observation.taskID }
        visualTargets[target.id] = target
        return target
    }

    func performVisualClick(targetID: UUID) async throws {
        guard let target = visualTargets[targetID] else { throw ControlRuntimeError.staleVisualObservation }
        let command = VisualClickCommand(sessionID: target.taskID,
            visualObservationID: target.observationID, processIdentifier: target.processIdentifier,
            bundleIdentifier: target.bundleIdentifier, windowID: target.windowID,
            normalizedBounds: target.bounds)
        try await monitor.measure(.control, operation: "visual_click") {
            try await localControl.visualClick(command)
        }
        visualTargets.removeValue(forKey: targetID)
        logger.record(ActivityEntry(action: AgentAction(capability: CapabilityRegistry.clickVisualUI, query: nil,
            resource: target.bundleIdentifier), status: .executed,
            summary: "Visual Click · \(target.description)"))
    }

    func discardVisual(_ observation: VisualObservation) async {
        localControl.discardVisual(sessionID: observation.taskID, observationID: observation.id)
        visualTargets = visualTargets.filter { $0.value.observationID != observation.id }
        try? FileManager.default.removeItem(at: observation.imageURL)
    }

    func endActiveSession() async {
        guard let sessionID = elements.values.first?.sessionID else { elements.removeAll(); return }
        localControl.endSession(sessionID)
        elements.removeAll()
        activeApplicationName = nil
    }

    func endSession(id: UUID) async {
        localControl.endSession(id)
        elements = elements.filter { $0.value.sessionID != id }
        visualTargets = visualTargets.filter { $0.value.taskID != id }
        if elements.isEmpty { activeApplicationName = nil }
    }

    func requestAccessibility() {
        accessibilityState = localControl.requestAccessibility()
        apply(localControl.status())
    }

    func requestVisualControl() {
        visualPermissionState = localControl.requestVisualControl()
        apply(localControl.status())
    }

    func restartHira() async {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.createsNewApplicationInstance = true
        do {
            _ = try await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration)
            NSApplication.shared.terminate(nil)
        } catch {
            errorMessage = "Quit and reopen Hira once to finish enabling Visual Control."
        }
    }

    private func apply(_ status: ControlStatusPayload) {
        accessibilityState = status.accessibility
        visualPermissionState = status.visualControl
        localControlState = status.accessibilityGranted ? .ready : .permissionRequired
        errorMessage = status.accessibility == .unavailable
            ? "Hira could not read the Accessibility permission state."
            : nil
    }
}

enum ControlRuntimeError: LocalizedError {
    case unavailable, targetUnavailable, targetMismatch, unknownHandle, unsupported, oversizedText
    case visualPermissionRequired, invalidVisualPath, staleVisualObservation, remoteFailure(String)
    var errorDescription: String? {
        switch self {
        case .unavailable: "Local Control is unavailable."
        case .targetUnavailable: "The target application is no longer running."
        case .targetMismatch: "Local Control returned state for a different task or application."
        case .unknownHandle: "The accessibility handle is unknown or expired. Inspect the app again."
        case .unsupported: "That semantic action is unavailable for this control."
        case .oversizedText: "Text must be 4,000 characters or fewer."
        case .visualPermissionRequired: "Visual Control requires optional Screen Recording access in Hira."
        case .invalidVisualPath: "Hira returned an unsafe visual observation path."
        case .staleVisualObservation: "The visual observation or target expired. Capture fresh state."
        case .remoteFailure(let message): message
        }
    }
}
