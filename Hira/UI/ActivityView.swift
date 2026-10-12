import SwiftUI

struct ActivityView: View {
    let logger: ActivityLogger
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Activity").font(.title2.bold())
                Text("Actual runtime events · Saved history").font(.caption).foregroundStyle(.secondary)
            }.padding(20)
            Divider()
            if logger.entries.isEmpty {
                ContentUnavailableView("No activity yet", systemImage: "list.bullet.rectangle",
                    description: Text("Tool invocations and permission decisions appear here."))
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        ForEach(logger.entries) { entry in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(entry.action.capability.name).font(.headline)
                                    Spacer()
                                    Text(entry.action.capability.risk.rawValue.capitalized).font(.caption)
                                }
                                if let query = entry.action.query { Text("Query: \(query)").textSelection(.enabled) }
                                Text("Folder: \(entry.action.resource)").font(.caption)
                                Text(entry.status.rawValue.capitalized)
                                    .foregroundStyle([.allowed, .executed, .undone, .fileRestored, .rollbackSucceeded].contains(entry.status) ? .green : .orange)
                                Text(entry.summary).font(.callout)
                                Text(entry.timestamp, style: .time).font(.caption).foregroundStyle(.secondary)
                            }
                            Divider()
                        }
                    }.padding(20)
                }
            }
            Spacer(minLength: 0)
        }.background(.background.secondary)
    }
}
