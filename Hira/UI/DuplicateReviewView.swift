import SwiftUI
import AppKit

struct DuplicateReviewView: View {
    @Bindable var photos: PhotosRuntime
    @Environment(\.dismiss) private var dismiss
    @State private var selection = ReviewKind.exact

    enum ReviewKind: String, CaseIterable { case exact = "Exact Duplicates", similar = "Similar Photos" }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Photos Review").font(.title2.bold())
                    Text("Detailed photo data stays in Hira's runtime.").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(20)
            Divider()
            Picker("Review", selection: $selection) {
                ForEach(ReviewKind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).padding()

            if selection == .exact { exactReview } else { similarReview }
        }
        .frame(minWidth: 760, idealWidth: 940, minHeight: 580, idealHeight: 720)
        .onDisappear { photos.releaseReviewResources() }
        .sheet(item: Binding(get: { photos.pendingDeletionPlan }, set: { value in
            if value == nil { photos.cancelPendingDeletion() }
        })) { plan in
            PhotoDeletionReviewView(plan: plan) { approved in
                photos.resolveDeletion(id: plan.id, approved: approved)
            }
        }
    }

    @ViewBuilder private var exactReview: some View {
        if photos.duplicateGroups.isEmpty {
            ContentUnavailableView("No exact duplicates", systemImage: "square.on.square", description: Text("Run Find Duplicates to hash local canonical still-image resources."))
        } else {
            let plan = photos.makeDeletionPlan()
            VStack(spacing: 0) {
                HStack {
                    summary("Groups", value: photos.duplicateGroups.count.formatted())
                    summary("Remove", value: plan.assetIDsToDelete.count.formatted())
                    summary("Estimated", value: PhotosView.bytes(plan.estimatedBytes))
                    summary("Special excluded", value: plan.specialAssetsExcluded.formatted())
                    Spacer()
                    Button("Prepare Removal Plan", systemImage: "trash") {
                        Task { _ = await photos.proposeDeletion() }
                    }.buttonStyle(.borderedProminent).disabled(plan.validation != .valid || photos.isBusy)
                }.padding(.horizontal, 20).padding(.bottom, 14)
                Divider()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(photos.duplicateGroups) { group in ExactDuplicateGroupView(photos: photos, group: group) }
                    }.padding(20)
                }
            }
        }
    }

    @ViewBuilder private var similarReview: some View {
        if photos.similarityGroups.isEmpty {
            ContentUnavailableView("No similar groups", systemImage: "photo.stack", description: Text("Run Find Similar to compare local thumbnails with Vision."))
        } else {
            VStack(alignment: .leading, spacing: 0) {
                Label("Review only — visual similarity is never treated as an exact duplicate and is excluded from batch deletion.", systemImage: "eye")
                    .font(.callout).foregroundStyle(.orange).padding(.horizontal, 20).padding(.bottom, 14)
                Divider()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(photos.similarityGroups) { group in SimilarPhotoGroupView(photos: photos, group: group) }
                    }.padding(20)
                }
            }
        }
    }

    private func summary(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.headline)
            Text(title).font(.caption).foregroundStyle(.secondary)
        }.frame(minWidth: 80, alignment: .leading)
    }
}

private struct ExactDuplicateGroupView: View {
    @Bindable var photos: PhotosRuntime
    let group: PhotoDuplicateGroup

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Exact SHA-256 match", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                        Text(group.recommendationReasons.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("Keeper", selection: keeperSelection) {
                        Text("Keep recommended").tag("recommended")
                        Text("Keep both").tag("both")
                    }.pickerStyle(.segmented).frame(width: 260)
                }
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(group.members) { asset in
                            PhotoAssetCard(asset: asset,
                                label: cardLabel(asset),
                                labelColor: isKeeper(asset) ? .green : asset.isSpecial ? .orange : .secondary,
                                thumbnail: { await photos.thumbnail(for: asset.localIdentifier) },
                                choose: asset.localIdentifier == selectedKeeperID ? nil : {
                                    photos.chooseKeeper(asset.localIdentifier, groupID: group.id)
                                })
                        }
                    }
                }
                if group.specialAssetsExcluded > 0 {
                    Label("\(group.specialAssetsExcluded) favourite, edited, RAW, or Live Photo asset\(group.specialAssetsExcluded == 1 ? " is" : "s are") excluded from removal.", systemImage: "shield.fill")
                        .font(.caption).foregroundStyle(.orange)
                }
            }.padding(8)
        }
    }

    private var selectedKeeperID: String { photos.chosenKeeperByGroup[group.id] ?? group.recommendedAssetID }
    private func isKeeper(_ asset: PhotoAssetItem) -> Bool { photos.keepBothGroupIDs.contains(group.id) || asset.localIdentifier == selectedKeeperID }
    private func cardLabel(_ asset: PhotoAssetItem) -> String {
        if photos.keepBothGroupIDs.contains(group.id) { return "KEEP" }
        if asset.localIdentifier == selectedKeeperID { return asset.localIdentifier == group.recommendedAssetID ? "RECOMMENDED TO KEEP" : "CHOSEN TO KEEP" }
        return asset.isSpecial ? "PROTECTED — MANUAL REVIEW" : "REMOVE CANDIDATE"
    }
    private var keeperSelection: Binding<String> {
        Binding(get: { photos.keepBothGroupIDs.contains(group.id) ? "both" : "recommended" }, set: { value in
            if value == "both" { photos.setKeepBoth(true, groupID: group.id) }
            else { photos.setKeepBoth(false, groupID: group.id); photos.chooseKeeper(group.recommendedAssetID, groupID: group.id) }
        })
    }
}

private struct SimilarPhotoGroupView: View {
    let photos: PhotosRuntime
    let group: PhotoSimilarityGroup
    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("Similar", systemImage: "photo.stack").font(.headline)
                    Spacer()
                    Text("Vision distance \(group.closestDistance, format: .number.precision(.fractionLength(3)))")
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(group.members) { asset in
                            PhotoAssetCard(asset: asset, label: "REVIEW ONLY", labelColor: .blue,
                                thumbnail: { await photos.thumbnail(for: asset.localIdentifier) }, choose: nil)
                        }
                    }
                }
            }.padding(8)
        }
    }
}

private struct PhotoAssetCard: View {
    let asset: PhotoAssetItem
    let label: String
    let labelColor: Color
    let thumbnail: () async -> NSImage?
    let choose: (() -> Void)?
    @State private var image: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(.quaternary)
                if let image { Image(nsImage: image).resizable().scaledToFill() }
                else { ProgressView().controlSize(.small) }
            }.frame(width: 180, height: 150).clipShape(RoundedRectangle(cornerRadius: 8))
            Text(label).font(.caption2.bold()).foregroundStyle(labelColor)
            Text(asset.filename ?? "Photo").font(.callout.bold()).lineLimit(1).help(asset.filename ?? "Photo")
            Text("\(asset.pixelWidth) × \(asset.pixelHeight)").font(.caption)
            if let size = asset.fileSize { Text(PhotosView.bytes(size)).font(.caption) }
            if let date = asset.creationDate { Text(date, format: .dateTime.year().month().day().hour().minute()).font(.caption).foregroundStyle(.secondary) }
            if !badges.isEmpty { Text(badges.joined(separator: " · ")).font(.caption).foregroundStyle(.orange) }
            if let choose { Button("Choose this photo") { choose() }.controlSize(.small) }
        }.frame(width: 180, alignment: .leading).task(id: asset.localIdentifier) { image = await thumbnail() }
    }
    private var badges: [String] {
        var result: [String] = []
        if asset.isFavorite { result.append("Favourite") }
        if asset.isEdited { result.append("Edited") }
        if asset.isRAW { result.append("RAW") }
        if asset.isLivePhoto { result.append("Live Photo") }
        return result
    }
}
