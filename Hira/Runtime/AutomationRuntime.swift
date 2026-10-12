import Foundation
import Observation

@MainActor @Observable
final class AutomationRuntime {
    private struct AppHandle {
        let application: ApplicationItem
        let expiresAt: Date
    }

    private let applications: any ApplicationServicing
    private let shortcuts: any ShortcutsServicing
    private let store: RuntimeStore?
    private let logger: ActivityLogger
    private let monitor: PerformanceMonitor
    private let handleLifetime: TimeInterval
    private var handles: [String: AppHandle] = [:]

    private(set) var runningApplications: [ApplicationItem] = []
    private(set) var frontmostApplication: ApplicationItem?
    private(set) var registeredApplications: [RegisteredApplication] = []
    private(set) var registeredShortcuts: [RegisteredShortcut] = []
    private(set) var errorMessage: String?

    init(applications: any ApplicationServicing = ApplicationService(),
         shortcuts: (any ShortcutsServicing)? = nil, store: RuntimeStore?, logger: ActivityLogger,
         handleLifetime: TimeInterval = 900, monitor: PerformanceMonitor = .shared) {
        self.applications = applications
        self.shortcuts = shortcuts ?? ShortcutsService(applications: applications)
        self.store = store
        self.logger = logger
        self.handleLifetime = handleLifetime
        self.monitor = monitor
        registeredApplications = (try? store?.load(RegisteredApplication.self, category: "registered-application")) ?? []
        registeredShortcuts = (try? store?.load(RegisteredShortcut.self, category: "registered-shortcut")) ?? []
        registeredApplications.sort { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
        registeredShortcuts.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func refreshRunningApplications() -> String {
        runningApplications = monitor.measure(.automation, operation: "running applications") {
            applications.runningApplications()
        }
        frontmostApplication = applications.frontmostApplication()
        purgeHandles()
        let rows = runningApplications.map { item in
            let handle = addHandle(item)
            return "handle=\(handle)|name=\(safe(item.displayName))|running=true|frontmost=\(item.isFrontmost)"
        }
        audit(CapabilityRegistry.getRunningApplications, .allowed, "Returned \(rows.count) visible applications.")
        return "\(rows.count) running applications (maximum 100).\n" + rows.joined(separator: "\n")
    }

    func getFrontmostApplication() -> String {
        guard let item = applications.frontmostApplication() else {
            audit(CapabilityRegistry.getFrontmostApplication, .allowed, "No regular frontmost application.")
            return "No regular frontmost application is available."
        }
        frontmostApplication = item
        let handle = addHandle(item)
        audit(CapabilityRegistry.getFrontmostApplication, .allowed, "Returned frontmost application \(item.displayName).")
        return "handle=\(handle)|name=\(safe(item.displayName))|running=true|frontmost=true"
    }

    func currentFrontmostApplication() -> ApplicationItem? {
        let item = applications.frontmostApplication()
        frontmostApplication = item
        return item
    }

    func resolveApplication(name: String, bundleIdentifier: String?) -> String {
        do {
            let item = try monitor.measure(.automation, operation: "application resolution") {
                try resolve(name: name, bundleIdentifier: bundleIdentifier)
            }
            let handle = addHandle(item)
            audit(CapabilityRegistry.resolveApplication, .allowed, "Resolved \(item.displayName) through macOS.")
            return "handle=\(handle)|name=\(safe(item.displayName))|running=\(item.isRunning)"
        } catch {
            audit(CapabilityRegistry.resolveApplication, .denied, error.localizedDescription)
            return "Application resolution failed: \(error.localizedDescription)"
        }
    }

    func resolveApplicationItem(name: String, bundleIdentifier: String?) throws -> ApplicationItem {
        try resolve(name: name, bundleIdentifier: bundleIdentifier)
    }

    /// Cached, model-free check used by routing: is this an app Hira could launch by name?
    func knowsApplication(named name: String) -> Bool {
        (try? resolve(name: name, bundleIdentifier: nil)) != nil
    }

    func resolveApplicationHandle(name: String, bundleIdentifier: String? = nil) throws -> String {
        addHandle(try resolve(name: name, bundleIdentifier: bundleIdentifier))
    }

    func shortcut(named name: String, textInput: String?) throws -> ShortcutDispatch {
        let matches = registeredShortcuts.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        guard matches.count == 1, let item = matches.first else {
            throw matches.isEmpty ? AutomationError.shortcutNotRegistered : AutomationError.invalidShortcut
        }
        return try shortcut(for: item.id, textInput: textInput)
    }

    func listRegisteredShortcuts() -> String {
        guard !registeredShortcuts.isEmpty else { return "No Shortcuts are registered. Add one in Automation first." }
        return registeredShortcuts.map {
            "handle=\($0.id)|name=\(safe($0.name))|acceptsText=\($0.acceptsTextInput)"
        }.joined(separator: "\n")
    }

    func registerShortcut(name: String, acceptsTextInput: Bool) throws {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        try Self.validateShortcutName(cleaned)
        guard !registeredShortcuts.contains(where: { $0.name.caseInsensitiveCompare(cleaned) == .orderedSame }) else {
            throw AutomationError.invalidShortcut
        }
        let item = RegisteredShortcut(id: "shortcut-" + UUID().uuidString.lowercased(), name: cleaned,
                                      acceptsTextInput: acceptsTextInput)
        try store?.save(item, key: "registered-shortcut-\(item.id)", category: "registered-shortcut")
        registeredShortcuts.append(item)
        registeredShortcuts.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func removeShortcut(id: String) throws {
        guard let index = registeredShortcuts.firstIndex(where: { $0.id == id }) else {
            throw AutomationError.shortcutNotRegistered
        }
        try store?.remove(key: "registered-shortcut-\(id)")
        registeredShortcuts.remove(at: index)
    }

    func application(for handle: String) throws -> ApplicationItem {
        purgeHandles()
        guard let record = handles[handle] else { throw AutomationError.expiredHandle }
        return record.application
    }

    func shortcut(for handle: String, textInput: String?) throws -> ShortcutDispatch {
        guard let item = registeredShortcuts.first(where: { $0.id == handle }) else {
            throw AutomationError.shortcutNotRegistered
        }
        if let textInput {
            guard item.acceptsTextInput else { throw AutomationError.textInputNotAllowed }
            guard textInput.count <= 1_000 else { throw AutomationError.inputTooLong }
            guard !textInput.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) && $0 != "\n" && $0 != "\t" })
            else { throw AutomationError.inputTooLong }
        }
        return ShortcutDispatch(shortcut: item, textInput: textInput)
    }

    func safeWebAddress(_ value: String) throws -> SafeWebAddress {
        guard value.utf8.count <= 2_048, !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              let components = URLComponents(string: value),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              components.host?.isEmpty == false, components.user == nil, components.password == nil,
              let url = components.url else { throw AutomationError.invalidURL }
        return SafeWebAddress(url: url)
    }

    func launch(_ app: ApplicationItem) async throws {
        try await monitor.measure(.automation, operation: "launch application") {
            try await applications.launch(bundleIdentifier: app.bundleIdentifier)
        }
        try remember(app)
        audit(CapabilityRegistry.launchApplication, .executed, "Dispatched launch for \(app.displayName).")
    }

    func activate(_ app: ApplicationItem) throws {
        try monitor.measure(.automation, operation: "activate application") {
            try applications.activate(bundleIdentifier: app.bundleIdentifier)
        }
        try remember(app)
        audit(CapabilityRegistry.activateApplication, .executed, "Dispatched activation for \(app.displayName).")
    }

    func open(resource: URL, item: AuthorizedResourceItem, with app: ApplicationItem?) async throws {
        try await monitor.measure(.automation, operation: "open authorised resource") {
            try await applications.open(resource: resource, with: app?.bundleIdentifier)
        }
        if let app { try remember(app) }
        audit(CapabilityRegistry.openResource, .executed, "Dispatched open for \(item.relativePath).")
    }

    func open(_ address: SafeWebAddress) async throws {
        try await monitor.measure(.automation, operation: "open web URL") {
            try await applications.openWebURL(address.url)
        }
        audit(CapabilityRegistry.openURL, .executed, "Dispatched open for \(address.displayAddress).")
    }

    func run(_ dispatch: ShortcutDispatch) async throws {
        try await monitor.measure(.automation, operation: "dispatch shortcut") {
            try await shortcuts.dispatch(name: dispatch.shortcut.name, textInput: dispatch.textInput)
        }
        audit(CapabilityRegistry.runShortcut, .executed,
              "Dispatched Shortcut \(dispatch.shortcut.name)\(dispatch.hadTextInput ? " with text input" : "").")
    }

    private func resolve(name: String, bundleIdentifier: String?) throws -> ApplicationItem {
        let cleanedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedName.isEmpty, cleanedName.count <= 200 else { throw AutomationError.invalidApplication }
        if let bundleIdentifier {
            let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-")
            guard bundleIdentifier.count <= 255, bundleIdentifier.contains("."),
                  bundleIdentifier.unicodeScalars.allSatisfy(allowed.contains),
                  let item = applications.installedApplication(bundleIdentifier: bundleIdentifier),
                  item.displayName.caseInsensitiveCompare(cleanedName) == .orderedSame else {
                throw AutomationError.applicationNotFound
            }
            return item
        }
        var candidates = applications.runningApplications().filter {
            $0.displayName.caseInsensitiveCompare(cleanedName) == .orderedSame
        }
        if let installed = applications.installedApplication(named: cleanedName) {
            candidates.append(installed)
        }
        candidates += registeredApplications.compactMap { registered in
            guard registered.displayName.caseInsensitiveCompare(cleanedName) == .orderedSame else { return nil }
            return applications.installedApplication(bundleIdentifier: registered.bundleIdentifier)
        }
        let unique = Dictionary(candidates.map { ($0.bundleIdentifier, $0) }, uniquingKeysWith: { first, _ in first }).values
        guard unique.count == 1, let item = unique.first else {
            throw unique.isEmpty ? AutomationError.applicationNotFound : AutomationError.ambiguousApplication
        }
        return item
    }

    private func remember(_ item: ApplicationItem) throws {
        guard !registeredApplications.contains(where: { $0.bundleIdentifier == item.bundleIdentifier }) else { return }
        let value = RegisteredApplication(displayName: item.displayName, bundleIdentifier: item.bundleIdentifier)
        try store?.save(value, key: "registered-application-\(value.bundleIdentifier)", category: "registered-application")
        registeredApplications.append(value)
        registeredApplications.sort { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    private func addHandle(_ item: ApplicationItem) -> String {
        let handle = "app-" + UUID().uuidString.lowercased()
        handles[handle] = AppHandle(application: item, expiresAt: Date().addingTimeInterval(handleLifetime))
        return handle
    }
    private func purgeHandles() { handles = handles.filter { $0.value.expiresAt > Date() } }
    private static func validateShortcutName(_ value: String) throws {
        guard !value.isEmpty, value.count <= 200,
              !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw AutomationError.invalidShortcut
        }
    }
    private func safe(_ value: String) -> String {
        ModelContextLimits.boundedText(value.replacingOccurrences(of: "|", with: " ").replacingOccurrences(of: "\n", with: " "),
                                       limit: ModelContextLimits.modelFieldCharacters)
    }
    private func audit(_ capability: AgentCapability, _ status: ActivityEntry.Status, _ summary: String) {
        logger.record(ActivityEntry(action: AgentAction(capability: capability, query: nil, resource: "macOS automation"),
                                    status: status, summary: summary))
    }
}
