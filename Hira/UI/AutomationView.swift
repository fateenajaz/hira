import SwiftUI

struct AutomationView: View {
    let automation: AutomationRuntime
    @State private var shortcutName = ""
    @State private var acceptsTextInput = false
    @State private var localError: String?

    var body: some View {
        GroupBox("Automation") {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Applications").font(.headline)
                        if let app = automation.frontmostApplication {
                            Text("Frontmost: \(app.displayName)").font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text("Refresh only when needed; Hira does not poll.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button("Refresh", systemImage: "arrow.clockwise") { _ = automation.refreshRunningApplications() }
                }
                if !automation.runningApplications.isEmpty {
                    Text(automation.runningApplications.prefix(8).map(\.displayName).joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Divider()
                Text("Registered Shortcuts").font(.headline)
                Text("Only exact names you register here can be dispatched. Hira reports dispatch, not completion.")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(automation.registeredShortcuts) { shortcut in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(shortcut.name)
                            Text(shortcut.acceptsTextInput ? "Text input allowed (maximum 1,000 characters)" : "No text input")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Remove", role: .destructive) {
                            do { try automation.removeShortcut(id: shortcut.id) }
                            catch { localError = error.localizedDescription }
                        }
                    }
                }
                HStack {
                    TextField("Exact Shortcut name", text: $shortcutName)
                    Toggle("Allow text input", isOn: $acceptsTextInput).toggleStyle(.checkbox)
                    Button("Register") {
                        do {
                            try automation.registerShortcut(name: shortcutName, acceptsTextInput: acceptsTextInput)
                            shortcutName = ""
                            acceptsTextInput = false
                            localError = nil
                        } catch { localError = error.localizedDescription }
                    }.disabled(shortcutName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if let localError { Text(localError).font(.caption).foregroundStyle(.red) }
            }.padding(8)
        }
    }
}
