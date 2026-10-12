import Foundation

/// One central trust boundary for router-produced entities. An entity survives only when it is in
/// the request, conversation referents, deterministic discovery, or a previous runtime result.
enum EntityGroundingValidator {
    static func validate(_ proposed: RoutedAction, input: String, context: String = "",
                         environment: QuickIntentDetector.Environment = .init()) -> RoutedAction {
        var value = proposed
        let source = (QuickIntentDetector.normalized(input) + "\n" + context).lowercased()

        func words(_ text: String) -> [String] {
            text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
                .filter { $0.count > 1 && !["the", "this", "that", "folder", "file", "app"].contains($0) }
        }
        func stated(_ candidate: String) -> Bool {
            let clean = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { return false }
            let name = (clean as NSString).lastPathComponent.lowercased()
            if source.contains(clean.lowercased()) || source.contains(name) { return true }
            let significant = words(name)
            return !significant.isEmpty && significant.allSatisfy(source.contains)
        }
        func discovered(_ candidate: String) -> Bool {
            let expanded = (candidate as NSString).expandingTildeInPath
            let absolute = expanded.hasPrefix("/") ? expanded : NSHomeDirectory() + "/" + expanded
            return FileManager.default.fileExists(atPath: absolute)
        }
        func fileGrounded(_ candidate: String) -> Bool {
            QuickIntentDetector.isReferentPhrase(candidate) || stated(candidate) || discovered(candidate)
                || environment.referents.lastFiles.contains(candidate)
        }

        if let app = value.applicationName?.nonEmpty,
           !stated(app) && environment.referents.lastApplication?.caseInsensitiveCompare(app) != .orderedSame
             && !environment.isApplication(app) {
            value.applicationName = nil
        }
        if let path = value.path?.nonEmpty, !fileGrounded(path) { value.path = nil }
        value.paths = value.paths.filter(fileGrounded)
        if let folder = value.sourceFolder?.nonEmpty, !stated(folder) && !discovered(folder) { value.sourceFolder = nil }
        if let destination = value.destination?.nonEmpty, !stated(destination) && !discovered(destination) {
            value.destination = nil
        }
        if let newName = value.newName?.nonEmpty, !stated(newName) { value.newName = nil }
        if let address = value.url?.nonEmpty {
            let host = URL(string: address)?.host ?? address
            if !stated(address) && !stated(host) { value.url = nil }
        }
        if let title = value.title?.nonEmpty, !words(title).allSatisfy(source.contains) { value.title = nil }
        if value.dueISO8601?.nonEmpty != nil && !containsRequestedDate(in: input) { value.dueISO8601 = nil }
        if let goal = value.goal?.nonEmpty, !words(goal).allSatisfy(source.contains) { value.goal = nil }
        return value
    }

    static func containsRequestedDate(in input: String) -> Bool {
        let lower = input.lowercased()
        let relative = ["today", "tomorrow", "tonight", "next ", "this ", "in an hour", "in a hour",
                        "in one hour", "in two hours", "in ", "at ", "by "]
        if relative.contains(where: lower.contains) { return true }
        if lower.range(of: #"\b\d{1,4}[-/]\d{1,2}([-/]\d{1,4})?\b"#, options: .regularExpression) != nil { return true }
        let months = ["january", "february", "march", "april", "may", "june", "july", "august",
                      "september", "october", "november", "december", "monday", "tuesday", "wednesday",
                      "thursday", "friday", "saturday", "sunday"]
        return months.contains(where: lower.contains)
    }
}
