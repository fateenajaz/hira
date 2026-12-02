import CryptoKit
import Foundation
import Observation

extension LocalChatModel {
    var digest: String {
        switch self {
        case .small: "183715c435899236895da3869489cc30ac241476b4971a20285b1a462818a5b4"
        case .medium: "2bada8a7450677000f678be90653b85d364de7db25eb5ea54136ada5f3933730"
        case .large: "2049f5674b1e92b4464e5729975c9689fcfbf0b0e4443ccf10b5339f370f9a54"
        case .extraLarge: "eabc98a9bcbfce7fd70f3e07de599f8fda98120fefed5881934161ede8bd1a41"
        }
    }
    var bytes: Int64 {
        switch self { case .small: 986048512; case .medium: 4683073952; case .large: 8988110688; case .extraLarge: 19851336288 }
    }
    var displayName: String { "Qwen2.5 " + rawValue.components(separatedBy: ":").last!.uppercased() }
}

private final class TransferProgress: NSObject, URLSessionDownloadDelegate {
    let update: @Sendable (Int64) -> Void
    init(_ update: @escaping @Sendable (Int64) -> Void) { self.update = update }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) { update(totalBytesWritten) }
}

@MainActor @Observable
final class LocalModelLibrary {
    static let shared = LocalModelLibrary()
    private let root: URL
    private(set) var installed: Set<LocalChatModel> = []
    private(set) var downloading: LocalChatModel?
    private(set) var generating: LocalChatModel?
    private(set) var status = ""
    private(set) var fraction = 0.0
    private var transfer: Task<Void, Error>?

    init(root: URL = URL.applicationSupportDirectory.appending(path: "Hira/Models")) {
        self.root = root
        for model in LocalChatModel.allCases {
            if (try? file(model).resourceValues(forKeys: [.fileSizeKey]).fileSize) == Int(model.bytes) { installed.insert(model) }
        }
    }

    private func file(_ model: LocalChatModel) -> URL { root.appendingPathComponent(model.digest + ".gguf") }

    func install(_ model: LocalChatModel) async throws {
        if installed.contains(model) { return }
        guard downloading == nil else { throw ProviderError("Another model download is in progress.") }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if let free = try root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
           free < model.bytes + 256_000_000 { throw ProviderError("Free at least " + model.downloadSize + " before downloading.") }
        downloading = model
        fraction = 0
        status = "Downloading " + model.displayName
        defer { downloading = nil; transfer = nil }
        let destination = file(model)
        let task = Task {
            let delegate = TransferProgress { [weak self] bytes in
                Task { @MainActor in
                    guard let self, self.downloading == model else { return }
                    self.fraction = min(1, Double(bytes) / Double(model.bytes))
                }
            }
            let url = URL(string: "https://registry.ollama.ai/v2/library/qwen2.5/blobs/sha256:" + model.digest)!
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
            request.timeoutInterval = 120
            let (temp, response) = try await URLSession.shared.download(for: request, delegate: delegate)
            defer { try? FileManager.default.removeItem(at: temp) }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ProviderError("Model download failed. Please retry.") }
            status = "Verifying download…"
            let verify = Task.detached(priority: .utility) {
                let handle = try FileHandle(forReadingFrom: temp)
                defer { try? handle.close() }
                var hash = SHA256()
                while let data = try handle.read(upToCount: 4 << 20), !data.isEmpty {
                    try Task.checkCancellation()
                    hash.update(data: data)
                }
                return hash.finalize().map { String(format: "%02x", $0) }.joined()
            }
            let digest = try await withTaskCancellationHandler { try await verify.value } onCancel: { verify.cancel() }
            try Task.checkCancellation()
            guard digest == model.digest else { throw ProviderError("The model download was incomplete or damaged. Please retry.") }
            if FileManager.default.fileExists(atPath: destination.path) {
                _ = try FileManager.default.replaceItemAt(destination, withItemAt: temp)
            } else { try FileManager.default.moveItem(at: temp, to: destination) }
            installed.insert(model)
            status = ""
        }
        transfer = task
        do { try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() } }
        catch { status = ""; throw error }
    }

    func cancel() { transfer?.cancel() }

    func delete(_ model: LocalChatModel) throws {
        guard generating != model, downloading != model else { throw ProviderError("Wait for the current operation to finish.") }
        let url = file(model)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        installed.remove(model)
    }

    func generate(model: LocalChatModel, instructions: String, message: String, json: Bool) async throws -> String {
        guard installed.contains(model) else { throw ProviderError("Download " + model.displayName + " in Settings → Conversation.") }
        guard generating == nil else { throw ProviderError("The local model is already answering a request.") }
        generating = model
        defer { generating = nil }
        let url = file(model)
        let work = Task.detached(priority: .userInitiated) {
            try LocalInference.generate(file: url, instructions: instructions, message: message, json: json)
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }
}
