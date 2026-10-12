enum CapabilityRegistry {
    static let list = AgentCapability(id: "file.list", name: "List Files", description: "List immediate children of the authorised folder.", risk: .safe)
    static let search = AgentCapability(id: "file.search", name: "Search Files", description: "Search filenames and extensions recursively.", risk: .safe)
    static let createFolder = AgentCapability(id: "file.createFolder", name: "Create Folder", description: "Propose creating one folder at a relative path. Its parent must exist. Requires user approval.", risk: .sensitive)
    static let copy = AgentCapability(id: "file.copy", name: "Copy File", description: "Propose copying a regular file between relative paths in the authorised folder. No overwrite. Requires user approval.", risk: .sensitive)
    static let move = AgentCapability(id: "file.move", name: "Move File", description: "Propose moving a regular file between relative paths in the authorised folder. No overwrite. Requires user approval.", risk: .sensitive)
    static let rename = AgentCapability(id: "file.rename", name: "Rename", description: "Rename one file or folder in place. Never overwrites; a name collision follows the collision setting.", risk: .sensitive)
    static let organize = AgentCapability(id: "file.organize", name: "Organise Files", description: "Move or copy a deterministic selection of files or folders into one destination folder as a single undoable task.", risk: .sensitive)
    static let delete = AgentCapability(id: "file.delete", name: "Delete File", description: "Propose moving a regular file into Hira recovery. Recoverable, never permanently erased. Requires explicit destructive approval.", risk: .destructive)
    static let findPhotoDuplicates = AgentCapability(id: "photos.findDuplicates", name: "Find Duplicate Photos", description: "Scan local canonical still-image resources for exact SHA-256 matches.", risk: .safe)
    static let findSimilarPhotos = AgentCapability(id: "photos.findSimilar", name: "Find Similar Photos", description: "Compare local thumbnails with native Vision feature prints for review-only similarity groups.", risk: .safe)
    static let deletePhotoAssets = AgentCapability(id: "photos.deleteAssets", name: "Delete Duplicate Photos", description: "Delete reviewed concrete PhotoKit assets. Photos manages system recovery; Hira cannot undo this action.", risk: .destructive)
    static let findCalendarEvents = AgentCapability(id: "calendar.findEvents", name: "Find Calendar Events", description: "Query a bounded explicit date range.", risk: .safe)
    static let createCalendarEvent = AgentCapability(id: "calendar.createEvent", name: "Create Calendar Event", description: "Create one reviewed event with explicit resolved times.", risk: .sensitive)
    static let updateCalendarEvent = AgentCapability(id: "calendar.updateEvent", name: "Update Calendar Event", description: "Update one resolved non-recurring event after review.", risk: .sensitive)
    static let deleteCalendarEvent = AgentCapability(id: "calendar.deleteEvent", name: "Delete Calendar Event", description: "Delete one resolved non-recurring event after destructive review.", risk: .destructive)
    static let findReminders = AgentCapability(id: "reminders.find", name: "Find Reminders", description: "Query a bounded set of reminders.", risk: .safe)
    static let createReminder = AgentCapability(id: "reminders.create", name: "Create Reminder", description: "Create one reviewed reminder.", risk: .sensitive)
    static let updateReminder = AgentCapability(id: "reminders.update", name: "Update Reminder", description: "Update one resolved reminder after review.", risk: .sensitive)
    static let completeReminder = AgentCapability(id: "reminders.complete", name: "Complete Reminder", description: "Complete or uncomplete one resolved reminder after review.", risk: .sensitive)
    static let deleteReminder = AgentCapability(id: "reminders.delete", name: "Delete Reminder", description: "Delete one resolved reminder after destructive review.", risk: .destructive)
    static let productivityPlan = AgentCapability(id: "productivity.plan", name: "Productivity Plan", description: "A reviewed Calendar, Reminders, and folder plan.", risk: .sensitive)
    static let getRunningApplications = AgentCapability(id: "app.getRunning", name: "Get Running Apps", description: "Read the bounded list of visible running applications.", risk: .safe)
    static let getFrontmostApplication = AgentCapability(id: "app.getFrontmost", name: "Get Frontmost App", description: "Read the current regular frontmost application.", risk: .safe)
    static let resolveApplication = AgentCapability(id: "app.resolve", name: "Resolve Application", description: "Resolve one exact application through macOS and return an opaque short-lived handle.", risk: .safe)
    static let launchApplication = AgentCapability(id: "app.launch", name: "Launch Application", description: "Launch one resolved application after native review.", risk: .sensitive)
    static let activateApplication = AgentCapability(id: "app.activate", name: "Activate Application", description: "Bring one resolved running application forward after native review.", risk: .sensitive)
    static let openResource = AgentCapability(id: "app.openFile", name: "Open File or Folder", description: "Open one revalidated resource in the authorised folder after native review.", risk: .sensitive)
    static let openURL = AgentCapability(id: "app.openURL", name: "Open Web Address", description: "Open one reviewed http or https address after native review.", risk: .sensitive)
    static let listShortcuts = AgentCapability(id: "shortcut.listRegistered", name: "List Registered Shortcuts", description: "List user-approved Shortcuts using opaque handles.", risk: .safe)
    static let runShortcut = AgentCapability(id: "shortcut.run", name: "Run Shortcut", description: "Dispatch one registered Shortcut through the official URL scheme after native review.", risk: .sensitive)
    static let inspectUI = AgentCapability(id: "ui.inspect", name: "Inspect Application UI", description: "Read one approved bounded semantic Accessibility snapshot for the current task.", risk: .sensitive)
    static let pressUI = AgentCapability(id: "ui.press", name: "Press UI Control", description: "Press one concrete enabled Accessibility control after native review.", risk: .sensitive)
    static let setTextUI = AgentCapability(id: "ui.setText", name: "Set UI Text", description: "Set one concrete writable non-secure Accessibility text control after native review.", risk: .sensitive)
    static let focusUI = AgentCapability(id: "ui.focus", name: "Focus UI Control", description: "Focus one concrete Accessibility control after native review.", risk: .sensitive)
    static let inspectVisualUI = AgentCapability(id: "ui.visual.inspect", name: "Visual UI Inspection", description: "Capture one authorised target window for local visual understanding when Accessibility is insufficient.", risk: .sensitive)
    static let clickVisualUI = AgentCapability(id: "ui.visual.click", name: "Visual Click", description: "Primary-click one current task-scoped visual target when no semantic Accessibility action is available.", risk: .sensitive)
    static let performUITask = AgentCapability(id: "ui.performTask", name: "Perform Application Task", description: "Perform one bounded task in one authorised application using Accessibility first and optional Visual Control only when needed.", risk: .sensitive)
    static let all = [list, search, createFolder, copy, move, rename, organize, delete, findPhotoDuplicates, findSimilarPhotos, deletePhotoAssets,
                      findCalendarEvents, createCalendarEvent, updateCalendarEvent, deleteCalendarEvent,
                      findReminders, createReminder, updateReminder, completeReminder, deleteReminder, productivityPlan,
                      getRunningApplications, getFrontmostApplication, resolveApplication, launchApplication,
                      activateApplication, openResource, openURL, listShortcuts, runShortcut,
                      inspectUI, pressUI, setTextUI, focusUI, inspectVisualUI, clickVisualUI, performUITask]

    static func capability(id: String) -> AgentCapability? { all.first { $0.id == id } }

    static var planningCatalog: [PlanningCapability] {
        all.map { capability in
            let domain: TaskDomain = switch capability.id.split(separator: ".").first.map(String.init) {
            case "file": .files
            case "photos": .photos
            case "calendar": .calendar
            case "reminders": .reminders
            case "app": .applications
            case "shortcut": .shortcuts
            default: .uiControl
            }
            let constraints: String = switch capability.id {
            case "ui.performTask": "One target app and at most 12 actions; AX first; optional visual fallback; credentials and security UI blocked."
            case "app.openURL": "HTTP(S) only; user info in URLs rejected."
            case "app.openFile": "Authorised folder only."
            case "file.copy", "file.move": "Relative paths in the authorised folder; no overwrite."
            case "file.delete": "Recoverable Hira deletion only; never permanent."
            case "file.organize": "One destination folder; selection by explicit items or folder/extension/name/age filter."
            case "file.rename": "Same folder only; new name must not contain '/'."
            case "calendar.findEvents": "Explicit range no longer than 366 days."
            case "reminders.find": "Bounded query; ambiguity must be shown to the user."
            default: "Use only the concrete arguments required by this capability."
            }
            return PlanningCapability(identifier: capability.id, domain: domain,
                description: capability.description, risk: capability.risk,
                availability: .available, importantConstraints: constraints)
        }
    }
}

struct PlanningCapability: Sendable, Equatable {
    enum Availability: String, Sendable { case available, permissionRequired, unavailable }
    let identifier: String
    let domain: TaskDomain
    let description: String
    let risk: ActionRisk
    let availability: Availability
    let importantConstraints: String

    var compactDescription: String {
        "\(identifier)|domain=\(domain.rawValue)|risk=\(risk.rawValue)|\(description)|constraints=\(importantConstraints)"
    }
}
