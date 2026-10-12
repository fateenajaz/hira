import Foundation
struct ActionResult: Codable, Sendable {
    let items: [FileItem]
    let totalMatchCount: Int
    let truncated: Bool
    let scanIncomplete: Bool
    let skippedCount: Int

    func toolOutput() throws -> String {
        struct ToolItem: Encodable {
            let relativePath: String
            let isDirectory: Bool
            let size: Int?
            let modificationDate: Date?
        }
        struct ToolResult: Encodable {
            let items: [ToolItem]
            let totalMatchCount: Int
            let truncated: Bool
            let scanIncomplete: Bool
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        var boundedItems = items.prefix(ModelContextLimits.fileResults).map {
            ToolItem(relativePath: ModelContextLimits.boundedText($0.relativePath, limit: ModelContextLimits.filePathCharacters), isDirectory: $0.isDirectory,
                     size: $0.size, modificationDate: $0.modificationDate)
        }
        while true {
            let output = ToolResult(items: boundedItems, totalMatchCount: totalMatchCount,
                                    truncated: truncated || boundedItems.count < items.count, scanIncomplete: scanIncomplete)
            let data = try encoder.encode(output)
            if data.count <= ModelContextLimits.toolResultCharacters || boundedItems.isEmpty {
                return String(decoding: data, as: UTF8.self)
            }
            boundedItems.removeLast()
        }
    }
}
