import SwiftUI

struct AgentView: View {
    @Bindable var controller: AgentController
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Ask Hira").font(.headline)
            TextField("Show me all PDFs in this folder.", text: $controller.prompt, axis: .vertical)
                .lineLimit(3...6).textFieldStyle(.roundedBorder)
                .disabled(controller.isBusy)
                .accessibilityLabel("Ask Hira")
            HStack {
                Text("Search files or propose changes and multi-action plans.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if controller.isRunning { ProgressView().controlSize(.small) }
                Button(controller.isRunning ? "Working…" : "Run") { Task { await controller.run() } }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent).disabled(!controller.canRun)
            }
            Divider().padding(.vertical, 8)
            Text("Response").font(.headline)
            if let error = controller.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red).textSelection(.enabled)
            }
            if controller.errorMessage == nil || !controller.response.isEmpty {
                Text(controller.response.isEmpty ? (controller.isRunning ? "Hira is working on your request…" : "Your response will appear here.") : controller.response)
                    .foregroundStyle(controller.response.isEmpty ? .secondary : .primary)
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
