import AppKit
import Observation

@MainActor @Observable
final class FolderAccessManager: FolderPermissionProviding {
    private(set) var authorisedFolders: [URL] = []
    private(set) var accessMessage: String?
    private var scopedURLs: [URL] = []
    private var authorisedPermissions: [RuntimePermission] = []
    private let universalPermission: RuntimePermission
    private let store: RuntimeStore?
    let settings: HiraSettings
    private var restored = false
    private let files = FileService()

    init(store: RuntimeStore? = nil, settings suppliedSettings: HiraSettings? = nil,
         initialRestrictedPermissions: [RuntimePermission] = []) {
        self.store = store
        if let suppliedSettings {
            settings = suppliedSettings
        } else if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
                    || ProcessInfo.processInfo.environment["XCTestBundlePath"] != nil {
            let defaults = UserDefaults(suiteName: "Hira.LegacyRestrictedTests.\(UUID())")!
            defaults.set(FilesystemAccessMode.restricted.rawValue, forKey: "settings.filesystemAccessMode")
            settings = HiraSettings(defaults: defaults)
        } else {
            settings = .shared
        }
        universalPermission = .universal()
        authorisedPermissions = initialRestrictedPermissions
        authorisedFolders = initialRestrictedPermissions.map(\.root)
    }

    var selectedURL: URL? {
        settings.filesystemAccessMode == .universal
            ? FileManager.default.homeDirectoryForCurrentUser
            : authorisedFolders.first
    }

    func restore() async {
        guard !restored else { return }
        restored = true
        do {
            let bookmarks = try store?.load(FolderBookmark.self, category: "bookmark") ?? []
            var invalidBookmarkFound = false
            for bookmark in bookmarks {
                do {
                    let resolved = try BookmarkCodec.resolve(bookmark.data)
                    guard !resolved.stale else { invalidBookmarkFound = true; continue }
                    let scoped = resolved.url.startAccessingSecurityScopedResource()
                    guard PermissionEngine().canonical(resolved.url) == bookmark.permission.root,
                          try await files.rootIdentity(permission: bookmark.permission) == bookmark.rootIdentity else {
                        if scoped { resolved.url.stopAccessingSecurityScopedResource() }
                        invalidBookmarkFound = true
                        continue
                    }
                    if scoped { scopedURLs.append(resolved.url) }
                    authorisedFolders.append(resolved.url)
                    authorisedPermissions.append(bookmark.permission)
                } catch { invalidBookmarkFound = true; continue }
            }
            accessMessage = invalidBookmarkFound && settings.filesystemAccessMode == .restricted
                ? "Reauthorisation required. Choose the folder again." : nil
        } catch {
            accessMessage = "Some restricted-folder access needs reauthorisation. \(error.localizedDescription)"
        }
    }

    func chooseFolder() async {
        let panel = NSOpenPanel()
        panel.title = "Add a Restricted Folder"
        panel.message = "Hira will use this folder only when Restricted Folders mode is enabled."
        panel.prompt = "Add Folder"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        guard await panel.begin() == .OK, let url = panel.url else { return }
        let canonical = PermissionEngine().canonical(url)
        guard !authorisedPermissions.contains(where: { $0.root == canonical }) else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        do {
            var permission = RuntimePermission(root: url, mode: .restricted)
            let identity = try await files.rootIdentity(permission: permission)
            if let previous = try store?.load(FileTransaction.self, category: "transaction").first(where: {
                $0.prepared.permission.root == permission.root && $0.prepared.rootIdentity == identity
            }) { permission = previous.prepared.permission }
            let bookmark = FolderBookmark(permission: permission, rootIdentity: identity, data: try BookmarkCodec.create(url))
            try store?.save(bookmark, key: "authorised-folder-\(permission.id)", category: "bookmark")
            if scoped { scopedURLs.append(url) }
            authorisedFolders.append(url)
            authorisedPermissions.append(permission)
            accessMessage = nil
        } catch {
            if scoped { url.stopAccessingSecurityScopedResource() }
            accessMessage = "Folder was not added: \(error.localizedDescription)"
        }
    }

    func permission() throws -> RuntimePermission {
        if settings.filesystemAccessMode == .universal { return universalPermission }
        guard let permission = authorisedPermissions.first else { throw PermissionError.noFolder }
        return permission
    }

    func removeFolder(_ url: URL) {
        guard let index = authorisedFolders.firstIndex(where: { PermissionEngine().canonical($0) == PermissionEngine().canonical(url) }) else { return }
        let permission = authorisedPermissions[index]
        if let scopedIndex = scopedURLs.firstIndex(of: authorisedFolders[index]) {
            scopedURLs[scopedIndex].stopAccessingSecurityScopedResource()
            scopedURLs.remove(at: scopedIndex)
        }
        authorisedFolders.remove(at: index)
        authorisedPermissions.remove(at: index)
        do {
            try store?.remove(key: "authorised-folder-\(permission.id)")
            if authorisedFolders.isEmpty { try store?.remove(key: "authorised-folder") }
            accessMessage = nil
        } catch { accessMessage = "Could not forget the saved folder: \(error.localizedDescription)" }
    }

    func revoke() {
        if let selectedURL = authorisedFolders.first { removeFolder(selectedURL) }
    }

    func endAccess() {
        for url in scopedURLs { url.stopAccessingSecurityScopedResource() }
        scopedURLs.removeAll()
        authorisedFolders.removeAll()
        authorisedPermissions.removeAll()
    }
}
