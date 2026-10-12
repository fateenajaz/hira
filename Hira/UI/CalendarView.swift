import AppKit
import SwiftUI

struct CalendarView: View {
    @Bindable var runtime: ProductivityRuntime
    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Calendar", systemImage: "calendar").font(.headline)
                    Spacer()
                    permissionBadge(runtime.calendarAuthorization)
                }
                switch runtime.calendarAuthorization {
                case .notDetermined:
                    Text("Calendar access is optional and independent from Files, Photos, and Reminders.").font(.caption).foregroundStyle(.secondary)
                    Button("Allow Calendar Access") { Task { await runtime.requestCalendarAccess() } }.disabled(runtime.isBusy)
                case .fullAccess:
                    HStack {
                        Text("\(runtime.writableCalendarNames.count) writable calendar\(runtime.writableCalendarNames.count == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Upcoming 7 Days", systemImage: "arrow.clockwise") { Task { await loadUpcoming() } }.disabled(runtime.isBusy)
                    }
                    if runtime.recentEvents.isEmpty { Text("Ask Hira about tomorrow or this week.").font(.caption).foregroundStyle(.secondary) }
                    ForEach(runtime.recentEvents.prefix(4)) { event in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(event.title).font(.callout.bold())
                            Text(ProductivityFormatting.dateRange(event.startDate, event.endDate, allDay: event.isAllDay, timeZoneID: event.timeZoneIdentifier)).font(.caption)
                            Text(event.calendarName + (event.hasRecurrence ? " · Recurring · review only" : "")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                case .writeOnly:
                    Text("Calendar write-only access cannot support Hira's safe query-and-resolve flow. Grant Full Access in System Settings.").font(.caption).foregroundStyle(.orange)
                    settingsButton("Privacy_Calendars")
                case .denied, .restricted:
                    Text("Full Calendar access is unavailable. Files, Photos, and Reminders continue to work.").font(.caption).foregroundStyle(.secondary)
                    settingsButton("Privacy_Calendars")
                }
            }.padding(8)
        }
    }
    private func loadUpcoming() async {
        let start = Date()
        _ = await runtime.findEvents(start: start, end: Calendar.current.date(byAdding: .day, value: 7, to: start)!)
    }
}

func permissionBadge(_ status: EventKitAuthorizationState) -> some View {
    let text: String = switch status { case .notDetermined: "Not Authorised"; case .restricted: "Restricted"; case .denied: "Denied"; case .writeOnly: "Write Only"; case .fullAccess: "Full Access" }
    let color: Color = status == .fullAccess ? .green : status == .notDetermined ? .orange : .red
    return Text(text).font(.caption.bold()).padding(.horizontal, 8).padding(.vertical, 4)
        .background(color.opacity(0.14), in: Capsule()).foregroundStyle(color)
}

func settingsButton(_ pane: String) -> some View {
    Button("Open System Settings", systemImage: "gear") {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") { NSWorkspace.shared.open(url) }
    }
}
