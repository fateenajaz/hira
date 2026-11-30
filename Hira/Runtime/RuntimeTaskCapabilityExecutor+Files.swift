import Foundation

enum CollisionOutcome: Equatable {
    /// `replaced` is the recovery transaction for an existing item set aside by Replace, if any.
    case proceed(FileMutation, replaced: UUID?)
    case skip(String)
}

extension RuntimeTaskCapabilityExecutor {
    /// Applies Keep Both / Replace / Skip / Ask to a move, copy, or rename whose destination exists.
    /// Replace never overwrites: the existing item is first moved to Hira recovery (restorable).
    func applyCollisionPolicy(to mutation: FileMutation, policy: CollisionPolicy) async throws -> CollisionOutcome {
        switch mutation {
        case .move(let source, let destination):
            return try await resolveCollision(source: source, destination: destination, policy: policy) {
                .move(source: source, destination: $0)
            }
        case .copy(let source, let destination):
            return try await resolveCollision(source: source, destination: destination, policy: policy) {
                .copy(source: source, destination: $0)
            }
        case .createFolder, .delete:
            return .proceed(mutation, replaced: nil)
        }
    }

    private func resolveCollision(source: String, destination: String, policy: CollisionPolicy,
                                  rebuild: (String) -> FileMutation) async throws -> CollisionOutcome {
        guard try await runtimeFiles.itemExists(destination) else { return .proceed(rebuild(destination), replaced: nil) }
        switch policy {
        case .keepBoth:
            return .proceed(rebuild(try await runtimeFiles.keepBothDestination(for: destination)), replaced: nil)
        case .skip:
            return .skip("Skipped \((source as NSString).lastPathComponent): “\((destination as NSString).lastPathComponent)” already exists.")
        case .replace:
            let setAside = try await runtimeFiles.executeTaskFileMutation(.delete(source: destination), taskID: UUID())
            return .proceed(rebuild(destination), replaced: setAside.rollbackToken.flatMap(UUID.init(uuidString:)))
        case .ask:
            throw TaskOrchestratorError.clarification(
                "“\((destination as NSString).lastPathComponent)” already exists.", ["Keep Both", "Replace", "Skip"])
        }
    }

    /// For move/copy (not rename): when the destination is an existing folder, place the item inside it.
    func placingInsideExistingFolder(_ mutation: FileMutation) async throws -> FileMutation {
        switch mutation {
        case .move(let source, let destination), .copy(let source, let destination):
            guard FileService.trimmedFolder(source) != FileService.trimmedFolder(destination),
                  try await runtimeFiles.isFolder(destination) else { return mutation }
            let inside = FileService.trimmedFolder(destination) + "/" + (source as NSString).lastPathComponent
            if case .move = mutation { return .move(source: source, destination: inside) }
            return .copy(source: source, destination: inside)
        case .createFolder, .delete:
            return mutation
        }
    }

    /// One logical organise request: deterministic selection, then every item through the verified
    /// transaction path. The rollback token lists every transaction so Undo restores all of them.
    func organize(_ spec: FileOrganizeSpec, memory: TaskMemory, taskID: UUID) async throws -> TaskStepResult {
        let policy = collisionChoice(from: memory) ?? spec.collision ?? defaultCollisionPolicy
        var sources: [String] = []
        if spec.sources.isEmpty {
            sources = try await runtimeFiles.organizeCandidates(spec).map(\.path)
        } else {
            for reference in spec.sources {
                switch try await runtimeFiles.resolveLooseItem(reference) {
                case .found(let path): sources.append(path)
                case .notFound: throw TaskRuntimeExecutionError.notFound(reference)
                case .ambiguous(let candidates):
                    if let chosen = memory.resolvedResources["userSelection"], candidates.contains(chosen) {
                        sources.append(chosen)
                    } else {
                        throw TaskOrchestratorError.clarification(
                            "Which “\((reference as NSString).lastPathComponent)” do you mean?", candidates)
                    }
                }
            }
        }
        let destination = FileService.trimmedFolder(spec.destinationFolder)
        guard !sources.isEmpty || spec.requireNewDestination == true else {
            return TaskStepResult(summary: "Nothing matched in \(spec.sourceFolder ?? "that folder"). Nothing was moved.")
        }
        var transactions: [UUID] = []
        // Create any missing destination levels, each as its own undoable transaction.
        var built = ""
        for component in destination.split(separator: "/") {
            built = built.isEmpty ? (destination.hasPrefix("/") ? "/" : "") + component : built + "/" + component
            let exists = try await runtimeFiles.itemExists(built)
            if !exists || (spec.requireNewDestination == true && built == destination) {
                let result = try await runtimeFiles.executeTaskFileMutation(.createFolder(path: built), taskID: taskID)
                if let id = result.rollbackToken.flatMap(UUID.init(uuidString:)) { transactions.append(id) }
            }
        }
        var moved: [String] = []
        var movedFolders = 0
        var skipped = 0
        var failures: [String] = []
        for source in sources {
            let name = (source as NSString).lastPathComponent
            let target = destination + "/" + name
            guard FileService.trimmedFolder(source) != target else { skipped += 1; continue }
            let mutation: FileMutation = spec.operation == .move ? .move(source: source, destination: target)
                                                                 : .copy(source: source, destination: target)
            do {
                switch try await applyCollisionPolicy(to: mutation, policy: policy) {
                case .skip: skipped += 1
                case .proceed(let final, let replaced):
                    if let replaced { transactions.append(replaced) }
                    let isFolder = (try? await runtimeFiles.isFolder(source)) == true
                    let result = try await runtimeFiles.executeTaskFileMutation(final, taskID: taskID)
                    if let id = result.rollbackToken.flatMap(UUID.init(uuidString:)) { transactions.append(id) }
                    moved.append(final.destination)
                    if isFolder { movedFolders += 1 }
                }
            } catch let error as TaskOrchestratorError {
                throw error
            } catch {
                failures.append("\(name): \(error.localizedDescription)")
            }
        }
        let verb = spec.operation == .move ? "Moved" : "Copied"
        var summary = "\(verb) \(Self.itemPhrase(moved: moved, folders: movedFolders, spec: spec)) to \(Self.displayFolder(destination))"
        if skipped > 0 { summary += " · skipped \(skipped)" }
        if !failures.isEmpty { summary += " · \(failures.count) could not be \(spec.operation == .move ? "moved" : "copied"): \(failures[0])" }
        let token = try String(decoding: JSONEncoder().encode(OrganizeRollbackToken(transactions: transactions)), as: UTF8.self)
        var resources: [String: String] = ["organizedDestination": destination]
        for (index, path) in moved.prefix(20).enumerated() { resources["movedItem\(index + 1)"] = path }
        if moved.isEmpty && !failures.isEmpty { throw MutationError.io(summary) }
        return TaskStepResult(summary: summary + ".", resolvedResources: resources,
                              rollbackToken: transactions.isEmpty ? nil : token)
    }

    /// "“report.pdf”", "14 PDFs", "23 screenshots", "3 folders", "42 items (38 files, 4 folders)".
    static func itemPhrase(moved: [String], folders: Int, spec: FileOrganizeSpec) -> String {
        let count = moved.count
        if count == 1 { return "“\((moved[0] as NSString).lastPathComponent)”" }
        let files = count - folders
        if folders == 0 {
            if spec.screenshotsOnly { return "\(count) screenshots" }
            if spec.extensions.count == 1 { return "\(count) \(spec.extensions[0].uppercased())s" }
            return "\(count) files"
        }
        if files == 0 { return "\(count) folders" }
        return "\(count) items (\(files) file\(files == 1 ? "" : "s"), \(folders) folder\(folders == 1 ? "" : "s"))"
    }

    private func collisionChoice(from memory: TaskMemory) -> CollisionPolicy? {
        switch memory.resolvedResources["userSelection"] {
        case "Keep Both", "Keep both": .keepBoth
        case "Replace": .replace
        case "Skip": .skip
        default: nil
        }
    }
}
