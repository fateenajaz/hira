import Foundation
import FoundationModels

/// A compact model-facing read tool. The runtime still owns the distinct list/search capabilities.
struct InspectFilesTool: Tool {
    let name = "inspectFiles"
    let description = "List the folder when query is omitted, or recursively search filenames with one fragment or dotted extension. Use at most once per request."
    let runtime: HiraRuntime

    @Generable
    struct Arguments {
        @Guide(description: "Nil to list, or a name fragment such as copy or .pdf.")
        var query: String?
    }

    func call(arguments: Arguments) async throws -> String {
        if let query = arguments.query, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return await runtime.execute(.search(query: query))
        }
        return await runtime.execute(.list)
    }
}
