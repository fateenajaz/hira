import FoundationModels

struct DeleteFileTool: Tool {
    let name = "deleteFile"
    let description = CapabilityRegistry.delete.description
    let runtime: HiraRuntime
    @Generable struct Arguments {
        @Guide(description: "Concrete existing regular file path relative to the user's home or Restricted root. Preserve an absolute path only if supplied by the user. Never use ..; recovery paths are forbidden.")
        var source: String
    }
    func call(arguments: Arguments) async throws -> String {
        await runtime.propose(.delete(source: arguments.source))
    }
}
