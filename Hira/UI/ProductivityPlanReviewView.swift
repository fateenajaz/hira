import SwiftUI

struct ProductivityPlanReviewView: View {
    let plan: ProductivityPlan
    let decide: (Bool) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Hira proposes \(plan.actions.count) productivity action\(plan.actions.count == 1 ? "" : "s")").font(.title2.bold())
            Text(plan.title).font(.headline)
            Text(plan.summary).foregroundStyle(.secondary)
            HStack {
                Text("Highest risk: \(plan.highestRisk.rawValue.capitalized)").bold().foregroundStyle(plan.highestRisk == .destructive ? .red : .primary)
                Spacer()
                Text(plan.validation.rawValue.capitalized).foregroundStyle(plan.validation == .valid ? .green : .red)
            }
            if let error = plan.validationError { Text(error).foregroundStyle(.red) }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(plan.actions.enumerated()), id: \.element.id) { index, action in
                        VStack(alignment: .leading, spacing: 5) {
                            Text("\(index + 1). \(action.capability.name)").bold()
                            Text(action.summary).textSelection(.enabled)
                            if case .createEvent(let draft) = action.mutation, draft.usedDefaultDuration {
                                Label("Default duration: 1 hour", systemImage: "clock").font(.caption).foregroundStyle(.orange)
                            }
                            Text("Risk: \(action.capability.risk.rawValue.capitalized)").font(.caption).foregroundStyle(action.capability.risk == .destructive ? .red : .secondary)
                            if let error = action.validationError { Label(error, systemImage: "xmark.octagon.fill").foregroundStyle(.red) }
                        }
                        Divider()
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 390)
            if plan.highestRisk == .destructive {
                Text("Deletion is destructive. Hira stores a lightweight snapshot for best-effort recreation, which may receive a new EventKit identifier.").foregroundStyle(.orange)
            }
            if plan.containsNonReversibleActions {
                Label("App, URL, Shortcut, and external UI effects cannot be undone. Shortcut success means dispatched, not completed.",
                      systemImage: "arrow.up.forward.app")
                    .font(.caption).foregroundStyle(.orange)
            }
            Text("Nothing has executed. After approval, actions run in order. Failure triggers guarded best-effort rollback in reverse order.").font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(plan.validation == .valid ? "Cancel" : "Close", role: .cancel) { decide(false) }.keyboardShortcut(.cancelAction)
                Button("Approve Plan") { decide(true) }.buttonStyle(.borderedProminent).disabled(plan.validation != .valid)
            }
        }.padding(24).frame(width: 620)
    }
}
