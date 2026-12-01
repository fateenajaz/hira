import AppKit
import Foundation

@MainActor
protocol ApplicationServicing: AnyObject {
    func runningApplications() -> [ApplicationItem]
    func frontmostApplication() -> ApplicationItem?
    func installedApplication(bundleIdentifier: String) -> ApplicationItem?
    func installedApplication(named name: String) -> ApplicationItem?
    func launch(bundleIdentifier: String) async throws
    func activate(bundleIdentifier: String) throws
    func open(resource: URL, with bundleIdentifier: String?) async throws
    func openWebURL(_ url: URL) async throws
}

@MainActor
final class ApplicationService: ApplicationServicing {
    private let workspace: NSWorkspace
    init(workspace: NSWorkspace = .shared) { self.workspace = workspace }

    func runningApplications() -> [ApplicationItem] {
        let frontmost = workspace.frontmostApplication?.bundleIdentifier
        return workspace.runningApplications
            .filter { $0.activationPolicy == .regular && !$0.isTerminated && $0.bundleIdentifier != nil }
            .prefix(100)
            .map { app in
                ApplicationItem(displayName: app.localizedName ?? app.bundleIdentifier!,
                    bundleIdentifier: app.bundleIdentifier!, isRunning: true,
                    isFrontmost: app.bundleIdentifier == frontmost, processIdentifier: app.processIdentifier)
            }
            .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    func frontmostApplication() -> ApplicationItem? {
        guard let app = workspace.frontmostApplication, app.activationPolicy == .regular,
              !app.isTerminated, let bundle = app.bundleIdentifier else { return nil }
        return ApplicationItem(displayName: app.localizedName ?? bundle, bundleIdentifier: bundle,
            isRunning: true, isFrontmost: true, processIdentifier: app.processIdentifier)
    }

    func installedApplication(bundleIdentifier: String) -> ApplicationItem? {
        guard let url = workspace.urlForApplication(withBundleIdentifier: bundleIdentifier),
              let bundle = Bundle(url: url), bundle.bundleIdentifier == bundleIdentifier else { return nil }
        let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? url.deletingPathExtension().lastPathComponent
        let running = workspace.runningApplications.first { $0.bundleIdentifier == bundleIdentifier && !$0.isTerminated }
        return ApplicationItem(displayName: name, bundleIdentifier: bundleIdentifier,
            isRunning: running != nil, isFrontmost: running?.isActive == true,
            processIdentifier: running?.processIdentifier)
    }

    func installedApplication(named name: String) -> ApplicationItem? {
        guard let url = workspace.fullPath(forApplication: name).map(URL.init(fileURLWithPath:))
                ?? cachedApplicationURL(named: name) else { return nil }
        guard let bundle = Bundle(url: url), let bundleIdentifier = bundle.bundleIdentifier else { return nil }
        let displayName = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? url.deletingPathExtension().lastPathComponent
        guard displayName.caseInsensitiveCompare(name) == .orderedSame
                || url.deletingPathExtension().lastPathComponent.caseInsensitiveCompare(name) == .orderedSame else {
            return nil
        }
        let running = workspace.runningApplications.first { $0.bundleIdentifier == bundleIdentifier && !$0.isTerminated }
        return ApplicationItem(displayName: displayName, bundleIdentifier: bundleIdentifier,
            isRunning: running != nil, isFrontmost: running?.isActive == true,
            processIdentifier: running?.processIdentifier)
    }

    // MARK: Application-name cache

    /// Lowercased app name → bundle URL for the standard application folders. Built lazily on first use,
    /// validated on every hit, and rebuilt once on a miss (so newly installed apps are found) — no polling.
    private var nameIndex: [String: URL]?

    private func cachedApplicationURL(named name: String) -> URL? {
        let key = name.lowercased().replacingOccurrences(of: ".app", with: "")
        if let url = nameIndex?[key], FileManager.default.fileExists(atPath: url.path) { return url }
        nameIndex = Self.buildNameIndex()
        return nameIndex?[key]
    }

    static func buildNameIndex(fileManager: FileManager = .default) -> [String: URL] {
        let home = fileManager.homeDirectoryForCurrentUser
        let folders = ["/Applications", "/Applications/Utilities", "/System/Applications",
                       "/System/Applications/Utilities", "/System/Library/CoreServices/Applications"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) } + [home.appendingPathComponent("Applications", isDirectory: true)]
        var index: [String: URL] = [:]
        for folder in folders {
            guard let children = try? fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                                     options: [.skipsHiddenFiles]) else { continue }
            for app in children where app.pathExtension == "app" {
                let names = [app.deletingPathExtension().lastPathComponent,
                             (fileManager.displayName(atPath: app.path) as NSString).deletingPathExtension]
                for candidate in names where index[candidate.lowercased()] == nil { index[candidate.lowercased()] = app }
            }
        }
        return index
    }

    static func quitRunningApp(named name: String, workspace: NSWorkspace = .shared) async -> String {
        let matches = workspace.runningApplications.filter {
            $0.activationPolicy == .regular && !$0.isTerminated &&
                [$0.localizedName, $0.bundleIdentifier].compactMap { $0 }.contains { $0.caseInsensitiveCompare(name) == .orderedSame }
        }
        guard let app = matches.first else { return "I couldn’t find a running app named “" + name + "”." }
        guard matches.count == 1 else { return "Several running apps match that name. Use the bundle identifier." }
        guard app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return "To quit Hira, use its menu bar menu." }
        let title = app.localizedName ?? name
        guard app.terminate() else { return "macOS declined the request to quit " + title + "." }
        for _ in 0..<30 {
            if app.isTerminated { return "Quit " + title + "." }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return title + " is still running after the quit request. Check for an open dialog."
    }

    func launch(bundleIdentifier: String) async throws {
        guard let url = workspace.urlForApplication(withBundleIdentifier: bundleIdentifier) else {
            throw AutomationError.applicationNotFound
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            workspace.openApplication(at: url, configuration: configuration) { _, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: ()) }
            }
        }
    }

    func activate(bundleIdentifier: String) throws {
        guard let app = workspace.runningApplications.first(where: {
            $0.bundleIdentifier == bundleIdentifier && !$0.isTerminated
        }), app.activate(options: [.activateAllWindows]) else { throw AutomationError.applicationNotFound }
    }

    func open(resource: URL, with bundleIdentifier: String?) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            if let bundleIdentifier {
                guard let appURL = workspace.urlForApplication(withBundleIdentifier: bundleIdentifier) else {
                    continuation.resume(throwing: AutomationError.applicationNotFound)
                    return
                }
                workspace.open([resource], withApplicationAt: appURL, configuration: configuration) { _, error in
                    if let error { continuation.resume(throwing: error) }
                    else { continuation.resume(returning: ()) }
                }
            } else {
                workspace.open(resource, configuration: configuration) { _, error in
                    if let error { continuation.resume(throwing: error) }
                    else { continuation.resume(returning: ()) }
                }
            }
        }
    }

    func openWebURL(_ url: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            workspace.open(url, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: ()) }
            }
        }
    }
}

/// Reserved extension point for a future, separately reviewed automation adapter.
protocol ApplicationAutomationAdapter: Sendable {
    var isAvailable: Bool { get }
}

struct SandboxApplicationAutomationAdapter: ApplicationAutomationAdapter {
    let isAvailable = false
}
