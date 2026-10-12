import FoundationModels

struct ListFilesTool: Tool {
    let name = "listFiles"
    let description = CapabilityRegistry.list.description
    let runtime: HiraRuntime

    @Generable
    struct Arguments {}

    func call(arguments: Arguments) async throws -> String {
        await runtime.execute(.list)
    }
}
