import SwiftUI

struct HistoryView: View {
    let controller: AgentController
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("History").font(.title2.bold())
                Text("Saved actions and plans").font(.caption).foregroundStyle(.secondary)
            }.padding(20)
            Divider()
            if controller.runtime.transactions.transactions.isEmpty && controller.runtime.plans.groups.isEmpty
                && controller.photos.history.isEmpty && controller.productivity.groups.isEmpty
                && controller.taskOrchestrator.history.isEmpty && controller.undoService.transactions.isEmpty
                && controller.conversation.storedHistory.isEmpty {
                ContentUnavailableView("No history yet", systemImage: "clock.arrow.circlepath", description: Text("Approved changes and recoverable files appear here across launches."))
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        if !controller.undoService.transactions.isEmpty {
                            Text("Changes").font(.title3.bold())
                            ForEach(controller.undoService.transactions) { change in
                                HiraTransactionRow(change: change, busy: controller.isRunning) {
                                    controller.undo(transactionID: change.id)
                                }
                                Divider()
                            }
                        }
                        if !controller.conversation.storedHistory.isEmpty {
                            DisclosureGroup {
                                VStack(alignment: .leading, spacing: 8) {
                                    ForEach(controller.conversation.storedHistory.prefix(100)) { turn in
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(turn.role == .user ? "You" : "Hira").font(.caption.bold()).foregroundStyle(.secondary)
                                            Text(turn.text).font(.callout).textSelection(.enabled)
                                        }
                                    }
                                }.padding(.top, 8)
                            } label: {
                                Text("Conversations").font(.headline)
                            }
                            Divider()
                        }
                        if !controller.taskOrchestrator.history.isEmpty {
                            Text("Actions and Tasks").font(.title3.bold())
                        }
                        ForEach(controller.taskOrchestrator.history) { task in
                            DisclosureGroup {
                                VStack(alignment: .leading, spacing: 7) {
                                    Text(task.originalGoal).font(.callout)
                                    ForEach(task.stepSummaries, id: \.self) { Text($0).font(.caption) }
                                    if !task.externalEffects.isEmpty {
                                        Text("External effects: \(task.externalEffects.joined(separator: ", "))")
                                            .font(.caption).foregroundStyle(.orange)
                                    }
                                    if let rollback = task.rollbackSummary { Text(rollback).font(.caption).foregroundStyle(.secondary) }
                                }.padding(.top, 8)
                            } label: {
                                entryLabel(task.title, status: (task.origin == .simpleAction ? "Quick action · " : "Planned task · ")
                                    + task.finalStatus.rawValue.capitalized,
                                    risk: .safe, count: task.stepSummaries.count, countName: "step", date: task.startedAt)
                            }
                            Divider()
                        }
                        ForEach(controller.productivity.groups) { group in
                            DisclosureGroup {
                                VStack(alignment: .leading, spacing: 9) {
                                    Text(group.plan.summary).font(.callout)
                                    Text(group.message).font(.caption).foregroundStyle(.secondary)
                                    ForEach(Array(group.actions.enumerated()), id: \.element.id) { index, step in
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text("\(index + 1). \(step.planned.capability.name)").bold()
                                            Text(step.planned.summary).textSelection(.enabled)
                                            Text("Execution: \(step.execution.rawValue) · Rollback: \(step.rollback.rawValue)").font(.caption)
                                            if let transactionID = step.transactionID,
                                               let transaction = controller.productivity.transactions.first(where: { $0.id == transactionID }) {
                                                Text(transaction.message).font(.caption).foregroundStyle(.secondary)
                                            }
                                            if let error = step.error { Text(error).font(.caption).foregroundStyle(.red) }
                                        }
                                    }
                                    if group.canUndo {
                                        Button("Undo Plan", systemImage: "arrow.uturn.backward") { Task { await controller.undo(group) } }
                                            .disabled(controller.isBusy)
                                    }
                                    if group.actions.contains(where: { action in
                                        guard let mutation = action.planned.mutation else { return false }
                                        if case .deleteEvent = mutation { return true }
                                        if case .deleteReminder = mutation { return true }
                                        return false
                                    }) {
                                        Text("Deleted EventKit items are recreated best-effort and may receive new identifiers.").font(.caption).foregroundStyle(.orange)
                                    }
                                    if group.actions.contains(where: { action in
                                        guard let mutation = action.planned.mutation else { return false }
                                        switch mutation { case .pressUI, .setUIText, .focusUI: return true; default: return false }
                                    }) {
                                        Text("External UI effect · Undo unavailable").font(.caption).foregroundStyle(.orange)
                                    }
                                }.padding(.top, 8)
                            } label: {
                                entryLabel(group.plan.title, status: group.status.rawValue.capitalized,
                                    risk: group.plan.highestRisk, count: group.actions.count, countName: "action", date: group.timestamp)
                            }
                            Divider()
                        }
                        ForEach(controller.photos.history) { record in
                            DisclosureGroup {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(record.message).font(.callout).textSelection(.enabled)
                                    if record.scannedAssets > 0 { Text("Assets scanned: \(record.scannedAssets.formatted())").font(.caption) }
                                    if record.exactGroups > 0 { Text("Exact groups: \(record.exactGroups.formatted())").font(.caption) }
                                    if record.similarGroups > 0 { Text("Similar groups: \(record.similarGroups.formatted())").font(.caption) }
                                    if record.kind == .duplicateCleanup {
                                        Text("Assets submitted for deletion: \(record.affectedAssetIDs.count.formatted())").font(.caption)
                                        Text("Recovery is managed by Photos/system Recently Deleted semantics. Hira Undo is unavailable.")
                                            .font(.caption).foregroundStyle(.orange)
                                    }
                                    if record.estimatedBytes > 0 { Text("Estimated space: \(PhotosView.bytes(record.estimatedBytes))").font(.caption) }
                                }.padding(.top, 8)
                            } label: {
                                entryLabel(record.title, status: record.status.rawValue.capitalized,
                                    risk: record.risk,
                                    count: record.kind == .duplicateCleanup ? record.affectedAssetIDs.count : record.scannedAssets,
                                    countName: record.kind == .duplicateCleanup ? "asset" : "asset",
                                    date: record.timestamp)
                            }
                            Divider()
                        }
                        ForEach(controller.runtime.plans.groups) { group in
                            DisclosureGroup {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text(group.plan.summary).font(.callout)
                                    if let error = group.error { Text(error).foregroundStyle(.orange) }
                                    ForEach(Array(group.actions.enumerated()), id: \.element.id) { index, step in
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text("\(index + 1). \(step.action.capability.name)").bold()
                                            Text(step.action.operation.summary).textSelection(.enabled)
                                            Text("Execution: \(step.execution.rawValue)").font(.caption)
                                            if step.rollback != .notAttempted { Text("Rollback: \(step.rollback.rawValue)").font(.caption) }
                                            if let error = step.error ?? step.rollbackError { Text(error).font(.caption).foregroundStyle(.red) }
                                            if step.action.operation.isDelete,
                                               let transaction = controller.runtime.transactions.transactions.first(where: { $0.id == step.transactionID }), transaction.canUndo {
                                                Button("Restore File") { Task { await controller.undo(transaction) } }.disabled(!controller.canUndo(transaction))
                                            }
                                        }
                                        Divider()
                                    }
                                    if group.canUndo {
                                        Button("Undo Plan", systemImage: "arrow.uturn.backward") { Task { await controller.undo(group) } }
                                            .disabled(!controller.canUndo(group))
                                    }
                                    if group.permission.id != (try? controller.folders.permission().id) { scopeMessage }
                                }.padding(.top, 8)
                            } label: {
                                entryLabel(group.plan.title, status: group.status.rawValue.capitalized, risk: group.plan.highestRisk, count: group.actions.count, countName: "action", date: group.timestamp)
                            }
                            Divider()
                        }
                        ForEach(controller.runtime.transactions.transactions.filter { $0.groupID == nil }) { transaction in
                            DisclosureGroup {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(transaction.operation.summary).textSelection(.enabled)
                                    if transaction.operation.isDelete {
                                        Text(transaction.status == .expired ? "Undo Expired" : "Stored securely for Undo")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    if let hash = transaction.destinationFingerprint?.sha256 {
                                        Text("SHA-256: \(hash)").font(.caption.monospaced()).textSelection(.enabled)
                                    }
                                    if let error = transaction.undoError ?? transaction.executionError { Text(error).foregroundStyle(.red) }
                                    if transaction.canUndo {
                                        Button(transaction.operation.isDelete ? "Restore" : "Undo", systemImage: "arrow.uturn.backward") {
                                            Task { await controller.undo(transaction) }
                                        }.disabled(!controller.canUndo(transaction))
                                    }
                                    if transaction.prepared.permission.id != (try? controller.folders.permission().id) { scopeMessage }
                                }.padding(.top, 8)
                            } label: {
                                entryLabel(transaction.operation.capability.name,
                                    status: transaction.operation.isDelete && transaction.status == .completed ? "Recoverable" : transaction.status.rawValue.capitalized,
                                    risk: transaction.operation.capability.risk, count: 1, countName: "action", date: transaction.timestamp)
                            }
                            Divider()
                        }
                    }.padding(20)
                }
            }
            Spacer(minLength: 0)
        }.background(.background.secondary)
    }
    private var scopeMessage: some View { Text("Authorise the original folder to use Undo or Restore.").font(.caption).foregroundStyle(.secondary) }
    private func entryLabel(_ title: String, status: String, risk: ActionRisk, count: Int, countName: String, date: Date) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.headline)
            Text("\(status) · \(count) \(countName)\(count == 1 ? "" : "s")").font(.callout)
            Text(risk.rawValue.capitalized).font(.caption).foregroundStyle(risk == .destructive ? .red : .secondary)
            Text(date, format: .dateTime.month().day().hour().minute()).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// One Hira task's changes. Collapsed: what changed, when, and a reversibility badge. Expanded:
/// the affected items and Undo. Internal transaction identifiers never appear here.
private struct HiraTransactionRow: View {
    let change: HiraTransaction
    let busy: Bool
    let undo: () -> Void
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 6) {
                let resources = change.affectedResources
                if !resources.isEmpty {
                    Text(resources.prefix(5).joined(separator: ", ")
                         + (resources.count > 5 ? " and \(resources.count - 5) more" : ""))
                        .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if !change.irreversibleEffects.isEmpty {
                    Text("Not reversible: \(change.irreversibleEffects.joined(separator: ", "))")
                        .font(.caption).foregroundStyle(.orange)
                }
                if let message = change.undoMessage { Text(message).font(.caption).foregroundStyle(.secondary) }
                if change.canUndo {
                    Button(change.operations.count > 1 ? "Undo All Changes" : "Undo", systemImage: "arrow.uturn.backward", action: undo)
                        .disabled(busy)
                } else {
                    Text(change.status == .undone ? "Already undone."
                         : change.status == .expired ? "Undo Expired" : "Undo isn’t available for this change.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.top, 6)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(change.summary).font(.headline).lineLimit(2)
                    Text(change.createdAt, format: .dateTime.month().day().hour().minute())
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                ReversibilityBadge(label: change.statusLabel)
            }
            .contentShape(Rectangle())
            .onTapGesture { expanded.toggle() }
        }
    }
}

/// Undo Available · Partially Undoable · Not Reversible · Undone.
struct ReversibilityBadge: View {
    let label: String
    private var tint: Color {
        switch label {
        case "Undo Available": .green
        case "Partially Undoable": .orange
        case "Not Reversible": .red
        case "Undo Expired": .secondary
        default: .secondary
        }
    }
    var body: some View {
        Text(label)
            .font(.caption.weight(.medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 8).padding(.vertical, 2)
            .background(tint.opacity(0.12), in: Capsule())
            .accessibilityLabel("Reversibility: \(label)")
    }
}
