import SwiftUI

struct ControlTaskView: View {
    let loop: AgentExecutionLoop

    var body: some View {
        if let session = loop.session, !session.status.isTerminal || session.status == .stepLimitReached {
            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Hira is working in \(session.targetApplication.displayName)").font(.headline)
                            Text(session.userRequest).font(.callout).foregroundStyle(.secondary).lineLimit(3)
                        }
                        Spacer()
                        if session.status == .stepLimitReached {
                            Button("Stop", role: .destructive) { loop.stopAfterStepLimit() }
                            Button("Continue") { Task { await loop.continueAfterStepLimit() } }
                                .buttonStyle(.borderedProminent)
                        } else {
                            Button("Stop", role: .destructive) { loop.stop() }
                        }
                    }
                    ProgressView(value: Double(session.currentStep), total: Double(session.maximumSteps))
                    HStack {
                        Text("Step \(min(session.currentStep + 1, session.maximumSteps)) of \(session.maximumSteps)")
                        Spacer()
                        Text(loop.currentActivity)
                    }.font(.caption).foregroundStyle(.secondary)
                    ForEach(session.trace.suffix(4)) { entry in
                        Label(entry.summary, systemImage: entry.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .font(.caption).lineLimit(1)
                    }
                }.padding(8)
            }
        }
    }
}

struct ControlTaskApprovalView: View {
    let approval: ControlTaskApproval
    let resolve: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Control \(approval.applicationName) for this task?").font(.title2.bold())
            Text(approval.userRequest).textSelection(.enabled)
            VStack(alignment: .leading, spacing: 7) {
                Label("Inspect visible accessible controls", systemImage: "checkmark.circle")
                Label("Focus controls", systemImage: "checkmark.circle")
                Label("Enter non-sensitive text", systemImage: "checkmark.circle")
                Label("Press ordinary interface controls", systemImage: "checkmark.circle")
                Label("Use one local target-window screenshot only if Accessibility is insufficient", systemImage: "eye")
            }.font(.callout)
            Text("Hira stays in this application, prefers Accessibility, takes one action at a time, and verifies each action from fresh state. Visual Control is optional and risky actions require separate approval.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { resolve(false) }.keyboardShortcut(.cancelAction)
                Button("Start Task") { resolve(true) }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 520)
    }
}

struct UIActionApprovalView: View {
    let approval: UIActionApproval
    let resolve: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Hira needs approval").font(.title2.bold())
            LabeledContent("Action", value: approval.actionSummary)
            LabeledContent("Application", value: approval.applicationName)
            Text(approval.reason).font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel Task", role: .destructive) { resolve(false) }.keyboardShortcut(.cancelAction)
                Button("Allow Once") { resolve(true) }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 500)
    }
}
