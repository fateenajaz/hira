import Foundation
import FoundationModels

/// A closed proposal schema, not an execution language. No scripts, glob execution or arbitrary capabilities.
struct ProposeFilePlanTool: Tool {
    let name = "proposeFilePlan"
    let description = "Propose one reviewed plan of 1 to 100 concrete file changes. Prefer home-relative paths; preserve an explicit user-supplied absolute path only in Universal mode. Use exactly once for every modifying request."
    let runtime: HiraRuntime

    @Generable enum Kind: String { case createFolder, copy, move, delete }
    @Generable struct Step {
        var kind: Kind
        @Guide(description: "Home-relative source for copy, move, or delete; nil for createFolder. An explicit user-supplied absolute path may be preserved.")
        var source: String?
        @Guide(description: "Full home-relative path including filename for copy/move; folder path for createFolder; nil for delete. Never use .. or invent an absolute path.")
        var destination: String?
        func mutation() throws -> FileMutation {
            switch kind {
            case .createFolder:
                guard source == nil, let destination else { throw MutationError.io("Create-folder steps require only a destination.") }
                return .createFolder(path: destination)
            case .copy, .move:
                guard let source, let destination else { throw MutationError.io("Copy and move steps require source and destination paths.") }
                return kind == .copy ? .copy(source: source, destination: destination) : .move(source: source, destination: destination)
            case .delete:
                guard let source, destination == nil else { throw MutationError.io("Delete steps require only a source. Hira chooses the recovery location.") }
                return .delete(source: source)
            }
        }
    }
    @Generable struct Arguments {
        var title: String
        var summary: String
        @Guide(description: "Concrete ordered actions; create parents first and use one action per file.")
        var actions: [Step]
    }
    func call(arguments: Arguments) async throws -> String {
        do {
            return await runtime.proposePlan(title: arguments.title, summary: arguments.summary, operations: try arguments.actions.map { try $0.mutation() })
        } catch { return "Plan rejected before execution: \(error.localizedDescription)" }
    }
}
