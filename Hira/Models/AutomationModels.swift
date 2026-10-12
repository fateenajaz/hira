import Foundation

struct ApplicationItem: Codable, Sendable, Equatable, Identifiable {
    var id: String { bundleIdentifier }
    let displayName: String
    let bundleIdentifier: String
    let isRunning: Bool
    let isFrontmost: Bool
    let processIdentifier: Int32?

    init(displayName: String, bundleIdentifier: String, isRunning: Bool, isFrontmost: Bool,
         processIdentifier: Int32? = nil) {
        self.displayName = displayName
        self.bundleIdentifier = bundleIdentifier
        self.isRunning = isRunning
        self.isFrontmost = isFrontmost
        self.processIdentifier = processIdentifier
    }
}

struct RegisteredApplication: Codable, Sendable, Equatable, Identifiable {
    var id: String { bundleIdentifier }
    let displayName: String
    let bundleIdentifier: String
}

struct RegisteredShortcut: Codable, Sendable, Equatable, Identifiable {
    let id: String
    let name: String
    let acceptsTextInput: Bool
}

struct SafeWebAddress: Sendable, Equatable, Codable {
    let url: URL
    let displayAddress: String
    var reviewAddress: String { url.absoluteString }

    init(url: URL) {
        self.url = url
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.query = nil
        components?.fragment = nil
        displayAddress = components?.url?.absoluteString ?? "Approved web address"
    }

    private enum CodingKeys: String, CodingKey { case displayAddress }
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        displayAddress = try container.decode(String.self, forKey: .displayAddress)
        url = URL(string: displayAddress) ?? URL(string: "https://invalid.local")!
    }
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(displayAddress, forKey: .displayAddress)
    }
}

struct ShortcutDispatch: Sendable, Equatable, Codable {
    let shortcut: RegisteredShortcut
    let textInput: String?
    let hadTextInput: Bool

    private enum CodingKeys: String, CodingKey { case shortcut, suppliedTextInput }
    init(shortcut: RegisteredShortcut, textInput: String?) {
        self.shortcut = shortcut
        self.textInput = textInput
        hadTextInput = textInput != nil
    }
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        shortcut = try container.decode(RegisteredShortcut.self, forKey: .shortcut)
        textInput = nil
        hadTextInput = try container.decode(Bool.self, forKey: .suppliedTextInput)
    }
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(shortcut, forKey: .shortcut)
        try container.encode(hadTextInput, forKey: .suppliedTextInput)
    }
}

struct AuthorizedResourceItem: Codable, Sendable, Equatable {
    let relativePath: String
    let isDirectory: Bool
    let prospective: Bool
}

enum AutomationError: LocalizedError, Equatable {
    case invalidApplication
    case applicationNotFound
    case ambiguousApplication
    case expiredHandle
    case invalidURL
    case shortcutNotRegistered
    case invalidShortcut
    case textInputNotAllowed
    case inputTooLong
    case dispatchFailed
    case unsupported

    var errorDescription: String? {
        switch self {
        case .invalidApplication: "Use an exact application name or a valid bundle identifier."
        case .applicationNotFound: "The application could not be resolved through macOS."
        case .ambiguousApplication: "Multiple applications matched. Specify the exact app or bundle identifier."
        case .expiredHandle: "The opaque application handle is unknown or expired. Resolve the app again."
        case .invalidURL: "Only a valid http or https address without credentials can be opened."
        case .shortcutNotRegistered: "That Shortcut is not in Hira's user-approved registry."
        case .invalidShortcut: "Enter an exact Shortcut name without control characters."
        case .textInputNotAllowed: "This registered Shortcut does not accept text input."
        case .inputTooLong: "Shortcut text input must be 1,000 characters or fewer."
        case .dispatchFailed: "macOS did not accept the automation request."
        case .unsupported: "This automation is unavailable in the current sandbox adapter."
        }
    }
}
