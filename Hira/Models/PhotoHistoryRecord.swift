import Foundation

struct PhotoHistoryRecord: Identifiable, Codable, Sendable {
    enum Kind: String, Codable, Sendable { case exactScan, similarityScan, duplicateCleanup }
    enum Status: String, Codable, Sendable { case executing, completed, cancelled, failed, interrupted }
    var id = UUID()
    var timestamp = Date()
    let kind: Kind
    let title: String
    var status: Status
    let risk: ActionRisk
    let scannedAssets: Int
    let exactGroups: Int
    let similarGroups: Int
    var affectedAssetIDs: [String]
    let estimatedBytes: Int64
    var message: String
}
