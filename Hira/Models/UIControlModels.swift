import Foundation

struct UIInspectionRequest: Identifiable, Sendable {
    let id: UUID
    let applicationName: String
    let bundleIdentifier: String
}

struct UIControlActionDescriptor: Sendable, Equatable, Codable {
    enum Kind: String, Sendable, Equatable, Codable { case press, setText, focus }
    let kind: Kind
    let sessionID: UUID
    let observationID: UUID
    let processIdentifier: Int32?
    let handle: String
    let applicationName: String
    let bundleIdentifier: String
    let role: String
    let controlTitle: String
    let text: String?
    let textLength: Int?

    init(kind: Kind, sessionID: UUID, observationID: UUID, processIdentifier: Int32? = nil,
         handle: String, applicationName: String, bundleIdentifier: String,
         role: String, controlTitle: String, text: String? = nil) {
        self.kind = kind
        self.sessionID = sessionID
        self.observationID = observationID
        self.processIdentifier = processIdentifier
        self.handle = handle
        self.applicationName = applicationName
        self.bundleIdentifier = bundleIdentifier
        self.role = role
        self.controlTitle = controlTitle
        self.text = text
        textLength = text?.count
    }

    private enum CodingKeys: String, CodingKey {
        case kind, sessionID, observationID, processIdentifier, applicationName, bundleIdentifier, role, controlTitle, textLength
    }
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decode(Kind.self, forKey: .kind)
        sessionID = try container.decode(UUID.self, forKey: .sessionID)
        observationID = try container.decode(UUID.self, forKey: .observationID)
        processIdentifier = try container.decodeIfPresent(Int32.self, forKey: .processIdentifier)
        applicationName = try container.decode(String.self, forKey: .applicationName)
        bundleIdentifier = try container.decode(String.self, forKey: .bundleIdentifier)
        role = try container.decode(String.self, forKey: .role)
        controlTitle = try container.decode(String.self, forKey: .controlTitle)
        textLength = try container.decodeIfPresent(Int.self, forKey: .textLength)
        handle = ""
        text = nil
    }
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)
        try container.encode(sessionID, forKey: .sessionID)
        try container.encode(observationID, forKey: .observationID)
        try container.encodeIfPresent(processIdentifier, forKey: .processIdentifier)
        try container.encode(applicationName, forKey: .applicationName)
        try container.encode(bundleIdentifier, forKey: .bundleIdentifier)
        try container.encode(role, forKey: .role)
        try container.encode(controlTitle, forKey: .controlTitle)
        try container.encodeIfPresent(textLength, forKey: .textLength)
    }

    var summary: String {
        switch kind {
        case .press: "Press \(controlTitle) · \(applicationName)"
        case .setText: "Update \(controlTitle) · \(applicationName) · \(textLength ?? 0) characters"
        case .focus: "Focus \(controlTitle) · \(applicationName)"
        }
    }
    var historyRepresentation: UIControlActionDescriptor {
        UIControlActionDescriptor(kind: kind, sessionID: sessionID, observationID: observationID,
            processIdentifier: processIdentifier, handle: "", applicationName: applicationName,
            bundleIdentifier: bundleIdentifier, role: role, controlTitle: controlTitle,
            text: textLength.map { String(repeating: "•", count: min($0, 1)) })
    }
}

enum LocalControlState: String, Sendable { case unavailable, ready, permissionRequired }
