import SwiftUI

struct PlanReviewView: View {
    let plan: ActionPlan
    let decide: (Bool) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Hira proposes \(plan.actions.count) actions").font(.title2.bold())
            Text(plan.title).font(.headline)
            Text(plan.summary).foregroundStyle(.secondary)
            HStack {
                Text("Highest risk: \(plan.highestRisk.rawValue.capitalized)").bold()
                    .foregroundStyle(plan.highestRisk == .destructive ? .red : .primary)
                Spacer()
                Text(plan.validation.rawValue.capitalized)
                    .foregroundStyle(plan.validation == .valid ? .green : .red)
            }
            Text(plan.riskSummary).font(.caption)
            if plan.highestRisk == .destructive {
                Text("Deleted files remain recoverable. This plan never permanently erases files.").foregroundStyle(.orange)
            }
            if let error = plan.validationError { Text(error).foregroundStyle(.red) }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(plan.actions.enumerated()), id: \.element.id) { index, action in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(index + 1). \(action.capability.name)").bold()
                            Text(action.operation.summary).textSelection(.enabled)
                            Text(action.capability.risk.rawValue.capitalized).font(.caption).foregroundStyle(.secondary)
                            if let error = action.validationError { Label(error, systemImage: "xmark.octagon.fill").foregroundStyle(.red) }
                        }
                        Divider()
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 360)
            Text("Nothing has executed. Actions run in order after approval. If a step fails, Hira stops and attempts safe rollback in reverse order.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(plan.validation == .valid ? "Cancel" : "Close", role: .cancel) { decide(false) }.keyboardShortcut(.cancelAction)
                Button("Approve Plan") { decide(true) }.buttonStyle(.borderedProminent).disabled(plan.validation != .valid)
            }
        }.padding(24).frame(width: 560)
    }
}
