import SwiftUI

struct FolderAccessView: View {
    let controller: AgentController
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Authorised Folder").font(.headline)
            if let url = controller.folders.selectedURL {
                Label(url.lastPathComponent, systemImage: "folder.fill").font(.title3)
                Text(url.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            } else {
                Text("Choose a folder. Access is remembered securely; every modification needs approval.").foregroundStyle(.secondary)
            }
            if let message = controller.folders.accessMessage { Text(message).font(.callout).foregroundStyle(.orange) }
            HStack {
                Button("Choose Folder…", systemImage: "folder.badge.plus") {
                    Task { await controller.chooseFolder() }
                }
                if controller.folders.selectedURL != nil {
                    Button("Revoke Access") { controller.revokeFolder() }
                }
            }.disabled(controller.isBusy || controller.isChoosingFolder)
            Text("Search uses names and metadata. Copy and undo safety checks hash file contents locally.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
