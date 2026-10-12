import SwiftUI

struct ConfirmationView: View {
    let action: PendingAction
    let decide: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label("Hira wants to make a change", systemImage: "hand.raised.fill").font(.title2.bold())
            Text(action.title).font(.headline)
            if let source = action.operation.source {
                Text("From").font(.caption).foregroundStyle(.secondary)
                Text(source).textSelection(.enabled)
            }
            if action.operation.isDelete {
                Text("This file will remain recoverable in Hira History. It will not be permanently erased.").foregroundStyle(.orange)
            } else {
                Text(action.operation.source == nil ? "Folder to create" : "To").font(.caption).foregroundStyle(.secondary)
                Text(action.operation.destination).textSelection(.enabled)
            }
            Text("Inside authorised folder: \(action.folderName)").foregroundStyle(.secondary)
            Text("Risk: \(action.risk.rawValue.capitalized)").font(.callout.bold())
            Text("Nothing changes until you allow this action. Existing files will never be overwritten.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { decide(false) }.keyboardShortcut(.cancelAction)
                Button(action.operation.isDelete ? "Delete" : "Allow") { decide(true) }.buttonStyle(.borderedProminent)
            }
        }.padding(28).frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
    }
}
