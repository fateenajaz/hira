import SwiftUI

struct TaskProgressView: View {
    @Bindable var orchestrator: TaskOrchestrator
    var body: some View {
        if orchestrator.isPreparing || orchestrator.activePlan != nil {
            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(orchestrator.activePlan?.title ?? "Preparing task plan").font(.headline)
                            Text(statusText).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if orchestrator.isPreparing || orchestrator.isActive { ProgressView().controlSize(.small) }
                    }
                    if let plan = orchestrator.activePlan {
                        ForEach(plan.steps.sorted(by: { $0.order < $1.order })) { step in
                            HStack(alignment: .firstTextBaseline) {
                                Image(systemName: symbol(step.status)).foregroundStyle(color(step.status))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(CapabilityRegistry.capability(id: step.capabilityIdentifier)?.name ?? step.capabilityIdentifier)
                                    if let result = step.resultSummary {
                                        Text(result).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                    }
                                }
                            }
                        }
                    }
                    if orchestrator.isActive {
                        HStack {
                            Button("Stop") { orchestrator.stop() }
                            Button("Stop and Undo Safe Changes") { orchestrator.stop(undoSafeChanges: true) }
                                .disabled(orchestrator.activePlan?.steps.contains(where: { $0.status == .completed && $0.reversible }) != true)
                        }
                    }
                    if let error = orchestrator.errorMessage { Text(error).font(.caption).foregroundStyle(.red) }
                }.padding(8)
            } label: { Text("Tasks") }
        }
    }

    private var statusText: String {
        guard let plan = orchestrator.activePlan else { return "Planning…" }
        switch plan.status {
        case .awaitingApproval: return "Waiting for plan approval…"
        case .awaitingHighRiskApproval: return "Waiting for Allow Once approval…"
        case .awaitingUser: return "Waiting for your input…"
        case .running:
            guard plan.steps.indices.contains(plan.currentStep) else {
                return "Running…"
            }
            let step = plan.steps[plan.currentStep]
            if case .uiTask(let applicationName, _, _) = step.arguments {
                return "Controlling \(applicationName)… · step \(plan.currentStep + 1) of \(plan.steps.count)"
            }
            let name = CapabilityRegistry.capability(id: step.capabilityIdentifier)?.name
                ?? step.capabilityIdentifier
            return "Running step \(plan.currentStep + 1) of \(plan.steps.count): \(name)…"
        default:
            return "\(plan.completedCount) of \(plan.steps.count) · \(plan.status.rawValue.humanized)"
        }
    }

    private func symbol(_ status: TaskStepStatus) -> String {
        switch status {
        case .completed: "checkmark.circle.fill"
        case .running, .resolving: "circle.dotted"
        case .failed, .rollbackFailed: "xmark.circle.fill"
        case .blocked: "hand.raised.fill"
        case .rolledBack: "arrow.uturn.backward.circle.fill"
        case .skipped: "minus.circle"
        case .pending, .ready: "circle"
        }
    }
    private func color(_ status: TaskStepStatus) -> Color {
        switch status {
        case .completed: .green
        case .failed, .rollbackFailed, .blocked: .red
        case .running, .resolving: .accentColor
        default: .secondary
        }
    }
}

struct GeneralTaskReviewView: View {
    let request: TaskApprovalRequest
    let resolve: (Bool) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Review Task").font(.title2.bold())
            Text(request.title).font(.headline)
            Text(request.goal).foregroundStyle(.secondary)
            ScrollView { Text(request.review).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }
                .frame(maxHeight: 300)
            Label("Highest risk: \(request.highestRisk.rawValue.capitalized)", systemImage: "shield")
            Text("External effects such as Send, Submit, Purchase, or Publish are never included in this approval. Hira will stop immediately before them.")
                .font(.caption).foregroundStyle(.secondary)
            HStack { Spacer(); Button("Cancel") { resolve(false) }; Button("Run Task") { resolve(true) }.buttonStyle(.borderedProminent) }
        }.padding(24).frame(width: 560)
    }
}

struct ExternalEffectReviewView: View {
    let request: TaskEffectApprovalRequest
    let resolve: (Bool) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label("Ready for External Effect", systemImage: "exclamationmark.triangle.fill").font(.title2.bold()).foregroundStyle(.orange)
            Text(request.action).font(.headline)
            Text(request.reason).foregroundStyle(.secondary)
            Text("Allow Once applies only to this one action.").font(.caption)
            HStack { Spacer(); Button("Stop") { resolve(false) }; Button("Allow Once") { resolve(true) }.buttonStyle(.borderedProminent) }
        }.padding(24).frame(width: 500)
    }
}

struct TaskClarificationView: View {
    let request: TaskClarificationRequest
    let resolve: (String?) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Hira needs your input").font(.title2.bold())
            Text(request.prompt)
            ForEach(request.options, id: \.self) { option in
                Button(option) { resolve(option) }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack { Spacer(); Button("Stop") { resolve(nil) } }
        }.padding(24).frame(width: 500)
    }
}

private extension String {
    var humanized: String { replacingOccurrences(of: "HighRisk", with: " high-risk ").replacingOccurrences(of: "_", with: " ").capitalized }
}
