import SwiftUI

struct PhotoDeletionReviewView: View {
    let plan: PhotoDeletionPlan
    let decide: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label("Review Photos deletion", systemImage: "exclamationmark.triangle.fill")
                .font(.title2.bold()).foregroundStyle(.red)
            Text(plan.title).font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 8) {
                row("Groups", plan.groupIDs.count.formatted())
                row("Keep", plan.assetIDsToKeep.count.formatted())
                row("Remove", plan.assetIDsToDelete.count.formatted())
                row("Estimated space", PhotosView.bytes(plan.estimatedBytes))
                row("Special assets excluded", plan.specialAssetsExcluded.formatted())
                row("Risk", plan.risk.rawValue.capitalized)
            }
            Label("Photos manages Recently Deleted and any recovery period. Hira cannot undo this PhotoKit deletion.", systemImage: "clock.arrow.circlepath")
                .foregroundStyle(.orange)
            Text("Only the concrete assets shown in this reviewed exact-duplicate plan will be submitted to Photos. Similar-photo groups are excluded.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { decide(false) }.keyboardShortcut(.cancelAction)
                Button("Approve Deletion", role: .destructive) { decide(true) }
                    .buttonStyle(.borderedProminent)
            }
        }.padding(28).frame(width: 480).fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ title: String, _ value: String) -> some View {
        GridRow { Text(title).foregroundStyle(.secondary); Text(value).fontWeight(.semibold) }
    }
}
