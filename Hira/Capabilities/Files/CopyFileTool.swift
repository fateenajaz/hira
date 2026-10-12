import FoundationModels

struct CopyFileTool: Tool {
    let name = "copyFile"
    let description = CapabilityRegistry.copy.description
    let runtime: HiraRuntime

    @Generable
    struct Arguments {
        @Guide(description: "Existing file path relative to the user's home or Restricted root. Preserve an absolute path only if the user supplied it. Never use ..")
        var source: String
        @Guide(description: "Complete destination including filename, relative to the user's home or Restricted root. Its parent must exist. Never use ..")
        var destination: String
    }
    func call(arguments: Arguments) async throws -> String {
        await runtime.propose(.copy(source: arguments.source, destination: arguments.destination))
    }
}
