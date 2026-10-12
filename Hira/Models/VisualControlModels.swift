import Foundation

struct VisualOCRItem: Sendable, Equatable {
    let text: String
    let confidence: Float
    let bounds: NormalizedControlRect
}

struct VisualObservation: Identifiable, Sendable, Equatable {
    let id: UUID
    let taskID: UUID
    let axObservationID: UUID
    let targetApplication: String
    let bundleIdentifier: String
    let processIdentifier: Int32
    let windowID: UInt32
    let windowTitle: String?
    let pixelWidth: Int
    let pixelHeight: Int
    let imageURL: URL
    let ocrItems: [VisualOCRItem]
    let ocrTruncated: Bool
    let timestamp: Date
    let expiresAt: Date

    var isExpired: Bool { expiresAt <= Date() }

    func boundedOCRDescription() -> String {
        ocrItems.prefix(LocalControlConfiguration.maximumOCRItems).map {
            let text = ModelContextLimits.boundedText($0.text, limit: 160)
                .replacingOccurrences(of: "\n", with: " ")
            return "text=\(text)|confidence=\(String(format: "%.2f", $0.confidence))|bounds=\($0.bounds.x),\($0.bounds.y),\($0.bounds.width),\($0.bounds.height)"
        }.joined(separator: "\n")
    }
}

struct HybridUIObservation: Sendable, Equatable {
    let semantic: UIObservation
    let visual: VisualObservation
}

struct VisualTarget: Identifiable, Sendable, Equatable {
    let id: UUID
    let taskID: UUID
    let observationID: UUID
    let bundleIdentifier: String
    let processIdentifier: Int32
    let windowID: UInt32
    let bounds: NormalizedControlRect
    let description: String
    let associatedText: String?
    let confidence: Double
}

struct VisualTargetProposal: Sendable, Equatable {
    let observationID: UUID
    let bounds: NormalizedControlRect
    let description: String
    let associatedText: String?
    let confidence: Double
}

enum HybridAgentDecision: Sendable, Equatable {
    case semantic(UIAgentAction)
    case visualTarget(VisualTargetProposal)
    case done(String)
    case needsUser(String)
    case blocked(String)
}

@MainActor
protocol VisionTextAdapting: AnyObject {
    func recognizeText(in imageURL: URL) async throws -> (items: [VisualOCRItem], truncated: Bool)
}

@MainActor
protocol MultimodalDecisionProviding: AnyObject {
    func decision(goal: String, observation: HybridUIObservation,
                  previousStepResult: String?) async throws -> HybridAgentDecision
}
