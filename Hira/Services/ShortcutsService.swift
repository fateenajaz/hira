import Foundation

@MainActor
protocol ShortcutsServicing: AnyObject {
    func dispatch(name: String, textInput: String?) async throws
}

@MainActor
final class ShortcutsService: ShortcutsServicing {
    private let applications: any ApplicationServicing
    init(applications: any ApplicationServicing) { self.applications = applications }

    func dispatch(name: String, textInput: String?) async throws {
        var components = URLComponents()
        components.scheme = "shortcuts"
        components.host = "run-shortcut"
        var items = [URLQueryItem(name: "name", value: name)]
        if let textInput {
            items.append(URLQueryItem(name: "input", value: "text"))
            items.append(URLQueryItem(name: "text", value: textInput))
        }
        components.queryItems = items
        guard let url = components.url else { throw AutomationError.dispatchFailed }
        try await applications.openWebURL(url)
    }
}
