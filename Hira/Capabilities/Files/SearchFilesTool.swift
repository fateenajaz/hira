import FoundationModels

struct SearchFilesTool: Tool {
    let name = "searchFiles"
    let description = CapabilityRegistry.search.description
    let runtime: HiraRuntime

    @Generable
    struct Arguments {
        @Guide(description: "A filename fragment or extension, for example wiring, .pdf, or .swift. Use a leading dot for an exact extension filter. Never a directory path.")
        var query: String
    }

    func call(arguments: Arguments) async throws -> String {
        await runtime.execute(.search(query: arguments.query))
    }
}
