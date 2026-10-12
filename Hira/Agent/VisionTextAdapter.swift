import Foundation
import Vision

@MainActor
final class LocalVisionTextAdapter: VisionTextAdapting {
    func recognizeText(in imageURL: URL) async throws -> (items: [VisualOCRItem], truncated: Bool) {
        try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .fast
            request.usesLanguageCorrection = false
            request.automaticallyDetectsLanguage = true
            let handler = VNImageRequestHandler(url: imageURL, options: [:])
            try handler.perform([request])
            let observations = request.results ?? []
            let limited = observations.prefix(LocalControlConfiguration.maximumOCRItems)
            let items = limited.compactMap { observation -> VisualOCRItem? in
                guard let candidate = observation.topCandidates(1).first else { return nil }
                let box = observation.boundingBox
                let bounds = NormalizedControlRect(x: box.minX, y: 1 - box.maxY,
                                                   width: box.width, height: box.height)
                guard bounds.isValid else { return nil }
                let text = String(candidate.string.prefix(LocalControlConfiguration.maximumFieldCharacters))
                guard !text.isEmpty, !Self.looksSecure(text) else { return nil }
                return VisualOCRItem(text: text, confidence: candidate.confidence, bounds: bounds)
            }
            return (items, observations.count > LocalControlConfiguration.maximumOCRItems)
        }.value
    }

    nonisolated private static func looksSecure(_ text: String) -> Bool {
        let scalars = text.unicodeScalars
        return !scalars.isEmpty && scalars.allSatisfy { "•●▪︎*".unicodeScalars.contains($0) }
    }
}

enum VisualObservationFileStore {
    static func resolve(relativePath: String, fileManager: FileManager = .default) throws -> URL {
        guard !relativePath.hasPrefix("/"), !relativePath.contains("..") else {
            throw ControlRuntimeError.invalidVisualPath
        }
        let root = LocalControlConfiguration.visualDirectory(fileManager: fileManager).standardizedFileURL
        let url = fileManager.temporaryDirectory.appendingPathComponent(relativePath, isDirectory: false).standardizedFileURL
        guard url.deletingLastPathComponent() == root, url.pathExtension == "png" else {
            throw ControlRuntimeError.invalidVisualPath
        }
        return url
    }
}
