import Foundation
import Observation

@MainActor
protocol AccessibilityPermissionProviding: AnyObject {
    func isTrusted() throws -> Bool
    func requestPrompt() throws
}

@MainActor @Observable
final class AccessibilityPermissionController {
    private let provider: any AccessibilityPermissionProviding
    private(set) var state: AccessibilityPermissionState
    var onStateChange: ((AccessibilityPermissionState) -> Void)?

    init(provider: any AccessibilityPermissionProviding) {
        self.provider = provider
        do { state = try provider.isTrusted() ? .granted : .notGranted }
        catch { state = .unavailable }
    }

    func enableAccessibility() {
        guard state == .notGranted else { return }
        transition(to: .requestPending)
        do { try provider.requestPrompt() }
        catch { transition(to: .unavailable) }
    }

    func applicationDidBecomeActive() {
        do {
            transition(to: try provider.isTrusted() ? .granted : .notGranted)
        } catch {
            transition(to: .unavailable)
        }
    }

    func externalApplicationDidActivate() {
        guard state == .requestPending else { return }
        do {
            if try provider.isTrusted() { transition(to: .granted) }
        } catch {
            transition(to: .unavailable)
        }
    }

    private func transition(to newState: AccessibilityPermissionState) {
        guard state != newState else { return }
        state = newState
        onStateChange?(newState)
    }
}
