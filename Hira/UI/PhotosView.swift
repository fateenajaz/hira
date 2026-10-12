import SwiftUI
import AppKit

struct PhotosView: View {
    @Bindable var photos: PhotosRuntime
    let openReview: () -> Void

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    Label("Photos", systemImage: "photo.on.rectangle.angled").font(.headline)
                    Spacer()
                    statusBadge
                }

                switch photos.authorization {
                case .notDetermined:
                    Text("Photos access is optional. Allow it to scan local still images for exact duplicates and visual similarity.")
                        .foregroundStyle(.secondary)
                    Button("Allow Photos Access", systemImage: "photo.badge.plus") {
                        Task { await photos.requestAuthorization() }
                    }.disabled(photos.isBusy)
                case .authorized, .limited:
                    authorisedContent
                case .denied, .restricted:
                    Text("Hira cannot read Photos. You can change access in System Settings → Privacy & Security → Photos.")
                        .foregroundStyle(.secondary)
                    Button("Open Photos Privacy Settings", systemImage: "gear") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }

                if let message = photos.statusMessage {
                    Text(message).font(.caption).foregroundStyle(.orange)
                }
                if let error = photos.errorMessage {
                    Text(error).font(.callout).foregroundStyle(.red).textSelection(.enabled)
                }
            }.padding(8)
        }
    }

    @ViewBuilder private var authorisedContent: some View {
        HStack {
            Text(photos.assets.isEmpty ? "Access granted" : "\(photos.assets.count.formatted()) still image assets")
                .foregroundStyle(.secondary)
            if photos.isLoadingLibrary { ProgressView().controlSize(.small) }
            Spacer()
            Button("Refresh", systemImage: "arrow.clockwise") {
                Task { await photos.refreshLibraryStatus() }
            }.labelStyle(.iconOnly).disabled(photos.isBusy)
        }

        if let progress = photos.progress {
            VStack(alignment: .leading, spacing: 7) {
                Text("Scanning Photos — \(progress.kind.rawValue)").font(.callout.bold())
                ProgressView(value: Double(progress.completed), total: Double(max(progress.total, 1)))
                HStack {
                    Text("\(progress.completed.formatted()) / \(progress.total.formatted()) · \(progress.message)")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel", role: .cancel) { photos.cancelScan() }
                }
            }
        } else {
            HStack {
                Button("Find Duplicates", systemImage: "square.on.square") {
                    Task { _ = await photos.findExactDuplicates() }
                }
                Button("Find Similar", systemImage: "photo.stack") {
                    Task { _ = await photos.findSimilarPhotos() }
                }
                if !photos.duplicateGroups.isEmpty || !photos.similarityGroups.isEmpty {
                    Button("Open Review", systemImage: "rectangle.stack") { openReview() }
                        .buttonStyle(.borderedProminent)
                }
            }.disabled(!photos.canScan)
        }

        if !photos.duplicateGroups.isEmpty || !photos.similarityGroups.isEmpty {
            let candidates = photos.duplicateGroups.reduce(0) { $0 + $1.removableAssetIDs.count }
            let bytes = photos.duplicateGroups.reduce(Int64(0)) { $0 + $1.estimatedReclaimableBytes }
            let special = photos.duplicateGroups.reduce(0) { $0 + $1.specialAssetsExcluded }
            Text("\(candidates) exact duplicate asset\(candidates == 1 ? "" : "s") can potentially be removed · \(Self.bytes(bytes)) · \(special) special excluded · \(photos.similarityGroups.count) similar group\(photos.similarityGroups.count == 1 ? "" : "s")")
                .font(.caption).foregroundStyle(.secondary)
        }
        Text("Scanning and comparison run locally. iCloud downloads are disabled for the initial scan.")
            .font(.caption).foregroundStyle(.secondary)
    }

    private var statusBadge: some View {
        Text(statusText).font(.caption.bold()).padding(.horizontal, 8).padding(.vertical, 4)
            .background(statusColor.opacity(0.14), in: Capsule()).foregroundStyle(statusColor)
    }
    private var statusText: String {
        switch photos.authorization {
        case .notDetermined: "Not Authorised"
        case .authorized: "Authorised"
        case .limited: "Limited"
        case .denied: "Denied"
        case .restricted: "Restricted"
        }
    }
    private var statusColor: Color { photos.authorization.canReadWrite ? .green : photos.authorization == .notDetermined ? .orange : .red }
    static func bytes(_ value: Int64) -> String { ByteCountFormatter.string(fromByteCount: value, countStyle: .file) }
}
