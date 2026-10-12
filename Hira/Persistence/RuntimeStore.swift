import Foundation
import SwiftData
import Observation

/// SwiftData owns durability; versioned Codable payloads retain the typed runtime models.
@Model
final class StoredRuntimeRecord {
    @Attribute(.unique) var key: String
    var category: String
    var updatedAt: Date
    var schemaVersion: Int
    var payload: Data
    init(key: String, category: String, payload: Data) {
        self.key = key
        self.category = category
        self.payload = payload
        updatedAt = Date()
        schemaVersion = 1
    }
}

@MainActor @Observable
final class RuntimeStore {
    private let container: ModelContainer
    private let context: ModelContext
    private(set) var errorMessage: String?
    private let configuredURL: URL?
    private let inMemory: Bool

    init(url: URL? = nil, inMemory: Bool = false) throws {
        self.inMemory = inMemory
        configuredURL = inMemory ? nil : url
        let configuration = url.map { ModelConfiguration("HiraRuntime", url: $0, cloudKitDatabase: .none) }
            ?? ModelConfiguration("HiraRuntime", isStoredInMemoryOnly: inMemory, cloudKitDatabase: .none)
        container = try ModelContainer(for: StoredRuntimeRecord.self, configurations: configuration)
        context = ModelContext(container)
        context.autosaveEnabled = false
    }

    var storageSize: Int64 {
        guard !inMemory else { return 0 }
        if let configuredURL { return Self.size(of: configuredURL) }
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return 0 }
        return Self.size(of: support, matching: { $0.lastPathComponent.localizedCaseInsensitiveContains("HiraRuntime") })
    }

    private static func size(of url: URL, matching: ((URL) -> Bool)? = nil) -> Int64 {
        let manager = FileManager.default
        var total: Int64 = 0
        let candidates: [URL]
        if let matching, let children = try? manager.contentsOfDirectory(at: url, includingPropertiesForKeys: [.fileSizeKey]) {
            candidates = children.filter(matching)
        } else {
            candidates = [url, URL(fileURLWithPath: url.path + "-wal"), URL(fileURLWithPath: url.path + "-shm")]
        }
        for candidate in candidates {
            if let size = try? candidate.resourceValues(forKeys: [.fileSizeKey]).fileSize { total += Int64(size) }
        }
        return total
    }

    func checkHealth() throws {
        if let errorMessage { throw PersistenceError.failed(errorMessage) }
    }

    func load<T: Decodable>(_ type: T.Type, category: String) throws -> [T] {
        do {
            return try PerformanceMonitor.shared.measure(.persistence, operation: "load \(category)") {
                let selectedCategory = category
                let descriptor = FetchDescriptor<StoredRuntimeRecord>(predicate: #Predicate { $0.category == selectedCategory })
                return try context.fetch(descriptor).map {
                    guard $0.schemaVersion == 1 else { throw PersistenceError.failed("Unsupported history format. No data was changed.") }
                    return try JSONDecoder().decode(T.self, from: $0.payload)
                }
            }
        } catch { throw failed(error) }
    }

    func save<T: Encodable>(_ value: T, key: String, category: String) throws {
        try checkHealth()
        do {
            try PerformanceMonitor.shared.measure(.persistence, operation: "save \(category)") {
                let data = try JSONEncoder().encode(value)
                let selectedKey = key
                var descriptor = FetchDescriptor<StoredRuntimeRecord>(predicate: #Predicate { $0.key == selectedKey })
                descriptor.fetchLimit = 1
                if let record = try context.fetch(descriptor).first {
                    record.payload = data
                    record.updatedAt = Date()
                } else { context.insert(StoredRuntimeRecord(key: key, category: category, payload: data)) }
                try context.save()
            }
        } catch { context.rollback(); throw failed(error) }
    }

    func remove(key: String) throws {
        try checkHealth()
        do {
            try PerformanceMonitor.shared.measure(.persistence, operation: "remove record") {
                let selectedKey = key
                let descriptor = FetchDescriptor<StoredRuntimeRecord>(predicate: #Predicate { $0.key == selectedKey })
                for record in try context.fetch(descriptor) { context.delete(record) }
                try context.save()
            }
        } catch { context.rollback(); throw failed(error) }
    }

    private func failed(_ error: Error) -> PersistenceError {
        errorMessage = "History storage is unavailable. Changes are disabled to avoid losing recovery records. \(error.localizedDescription)"
        return .failed(errorMessage!)
    }
}

enum PersistenceError: LocalizedError {
    case failed(String)
    var errorDescription: String? { switch self { case .failed(let message): message } }
}
