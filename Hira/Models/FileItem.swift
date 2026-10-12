import Foundation
struct FileItem: Codable, Sendable {
    let filename: String
    let relativePath: String
    let fileExtension: String
    let isDirectory: Bool
    let size: Int?
    let modificationDate: Date?
}
