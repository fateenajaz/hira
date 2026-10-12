import SwiftUI

struct RemindersView: View {
    @Bindable var runtime: ProductivityRuntime
    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Reminders", systemImage: "checklist").font(.headline)
                    Spacer()
                    permissionBadge(runtime.reminderAuthorization)
                }
                switch runtime.reminderAuthorization {
                case .notDetermined:
                    Text("Reminders permission is requested separately from Calendar.").font(.caption).foregroundStyle(.secondary)
                    Button("Allow Reminders Access") { Task { await runtime.requestReminderAccess() } }.disabled(runtime.isBusy)
                case .fullAccess:
                    HStack {
                        Text("\(runtime.writableReminderListNames.count) writable list\(runtime.writableReminderListNames.count == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Due Next 7 Days", systemImage: "arrow.clockwise") { Task { await loadDue() } }.disabled(runtime.isBusy)
                    }
                    if runtime.recentReminders.isEmpty { Text("Ask Hira for incomplete reminders or reminders due soon.").font(.caption).foregroundStyle(.secondary) }
                    ForEach(runtime.recentReminders.prefix(4)) { reminder in
                        VStack(alignment: .leading, spacing: 2) {
                            Label(reminder.title, systemImage: reminder.isCompleted ? "checkmark.circle.fill" : "circle").font(.callout.bold())
                            Text(ProductivityFormatting.reminderDue(reminder.dueDate, dateOnly: reminder.dueIsDateOnly, timeZoneID: reminder.timeZoneIdentifier)).font(.caption)
                            Text(reminder.listName + (reminder.hasRecurrence ? " · Recurring · review only" : "")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                case .writeOnly:
                    Text("Full Reminders access is required for safe query-and-resolve operations.").font(.caption).foregroundStyle(.orange)
                    settingsButton("Privacy_Reminders")
                case .denied, .restricted:
                    Text("Reminders access is unavailable. Other Hira capabilities continue to work.").font(.caption).foregroundStyle(.secondary)
                    settingsButton("Privacy_Reminders")
                }
            }.padding(8)
        }
    }
    private func loadDue() async {
        let start = Calendar.current.startOfDay(for: Date())
        let end = Calendar.current.date(byAdding: .day, value: 7, to: start)!
        _ = await runtime.findReminders(start: start, end: end)
    }
}
