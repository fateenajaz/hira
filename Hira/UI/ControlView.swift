import SwiftUI

struct ControlView: View {
    let controller: AgentController
    var body: some View {
        GroupBox("Hira") {
            VStack(alignment: .leading, spacing: 10) {
                status("AI", active: controller.modelAvailable,
                       value: controller.modelAvailable ? "Available" : "Unavailable")
                status("Accessibility", active: controller.control.accessibilityGranted,
                       value: accessibilityText)
                status("Visual Control", active: controller.control.visualControlReady,
                       value: visualControlText)
                if let target = controller.control.activeApplicationName {
                    LabeledContent("Target", value: target)
                }
                HStack {
                    Button("Refresh Status", systemImage: "arrow.clockwise") {
                        Task { await controller.control.refreshStatus() }
                    }
                    if !controller.control.accessibilityGranted {
                        Button("Enable Accessibility") { controller.control.requestAccessibility() }
                    }
                    if !controller.control.visualControlReady {
                        Button("Enable Visual Control") { controller.control.requestVisualControl() }
                    }
                    if controller.control.visualPermissionState == .restartRequired {
                        Button("Restart Hira") { Task { await controller.control.restartHira() } }
                    }
                    Button("Inspect Frontmost App") {
                        guard let app = controller.automation.currentFrontmostApplication() else { return }
                        Task { _ = await controller.control.inspect(application: app) }
                    }.disabled(!controller.control.accessibilityGranted || controller.isBusy)
                }
                if let error = controller.control.errorMessage {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                }
                Text("Accessibility works without screen access. Optional Visual Control is requested only when semantic controls are insufficient.")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(8)
        }
    }
    private var accessibilityText: String {
        switch controller.control.accessibilityState {
        case .notGranted: "Not Granted"
        case .requestPending: "Waiting for Accessibility Approval"
        case .granted: "Granted"
        case .unavailable: "Unavailable"
        }
    }
    private var visualControlText: String {
        switch controller.control.visualPermissionState {
        case .granted: "Ready"
        case .notGranted: "Screen Access Required"
        case .requestPending: "Waiting for Approval"
        case .restartRequired: "Enabled · Restart Hira Once"
        case .unavailable: "Unavailable"
        }
    }
    private func status(_ name: String, active: Bool, value: String) -> some View {
        HStack {
            Circle().fill(active ? .green : .secondary).frame(width: 9, height: 9)
            Text(name).font(.headline).frame(width: 110, alignment: .leading)
            Text(value).foregroundStyle(.secondary)
        }
    }
}

struct UIInspectionReviewView: View {
    let request: UIInspectionRequest
    let decide: (Bool) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Allow UI inspection?").font(.title2.bold())
            Text(request.applicationName).font(.headline)
            Text("Hira will read a bounded summary of visible accessible controls for this task. Visible text may be included; secure fields are always redacted.")
                .foregroundStyle(.secondary)
            Label("Sensitive · expires when this task ends", systemImage: "accessibility")
                .font(.caption).foregroundStyle(.orange)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { decide(false) }.keyboardShortcut(.cancelAction)
                Button("Allow for This Task") { decide(true) }.buttonStyle(.borderedProminent)
            }
        }.padding(24).frame(width: 520)
    }
}
