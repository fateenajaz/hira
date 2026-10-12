import FoundationModels

struct CreateFolderTool: Tool {
    let name = "createFolder"
    let description = CapabilityRegistry.createFolder.description
    let runtime: HiraRuntime

    @Generable
    struct Arguments {
        @Guide(description: "Folder path relative to the user's home or Restricted root, e.g. Archive or Documents/Archive. Preserve an absolute path only if the user supplied it. Never use .. traversal.")
        var path: String
    }
    func call(arguments: Arguments) async throws -> String {
        await runtime.propose(.createFolder(path: arguments.path))
    }
}
