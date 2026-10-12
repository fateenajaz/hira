import AppKit
import EventKit
import XCTest
@testable import Hira

@MainActor
final class ProductivityRuntimeTests: XCTestCase {
    private var root: URL!
    private var folders: ProductivityTestFolders!
    private var files: TransactionManager!
    private var service: FakeEventKitService!
    private var runtime: ProductivityRuntime!
    private var store: RuntimeStore!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        folders = ProductivityTestFolders(root: root)
        store = try RuntimeStore(inMemory: true)
        files = TransactionManager(store: store)
        service = FakeEventKitService()
        runtime = ProductivityRuntime(service: service, folders: folders, files: files, store: store, logger: ActivityLogger(store: store))
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    func testCalendarAndReminderPermissionsAreIndependent() async {
        service.calendarStatus = .denied
        service.reminderStatus = .fullAccess
        runtime.refreshAuthorization()
        XCTAssertEqual(runtime.calendarAuthorization, .denied)
        XCTAssertEqual(runtime.reminderAuthorization, .fullAccess)
        let calendar = await runtime.findEvents(start: Date(), end: Date().addingTimeInterval(60))
        XCTAssertTrue(calendar.contains("denied"))
        let reminders = await runtime.findReminders(start: nil, end: nil)
        XCTAssertTrue(reminders.contains("0 reminders"))
    }

    func testEventQueryIsDateBoundedAndOutputUsesHandlesNotIdentifiers() async {
        service.events = (0..<60).map { event("secret-id-\($0)", title: "Meeting \($0)", start: Date().addingTimeInterval(Double($0 * 60))) }
        let output = await runtime.findEvents(start: Date().addingTimeInterval(-1), end: Date().addingTimeInterval(86_400))
        XCTAssertEqual(runtime.recentEvents.count, 50)
        XCTAssertTrue(output.contains("maximum 50"))
        XCTAssertTrue(output.contains("handle=event-"))
        XCTAssertFalse(output.contains("secret-id-"))
        let rejected = await runtime.findEvents(start: Date(), end: Date().addingTimeInterval(367 * 86_400))
        XCTAssertTrue(rejected.contains("rejected"))
    }

    func testEmptyAndAmbiguousEventResultsAreExplicit() async {
        let empty = await runtime.findEvents(start: Date(), end: Date().addingTimeInterval(60))
        XCTAssertTrue(empty.contains("0 events"))
        service.events = [event("1", title: "Hira Meeting"), event("2", title: "Hira Meeting")]
        let output = await runtime.findEvents(start: Date().addingTimeInterval(-10), end: Date().addingTimeInterval(7_200), titleContains: "Hira")
        XCTAssertTrue(output.contains("2 events"))
        XCTAssertEqual(output.components(separatedBy: "handle=event-").count - 1, 2)
        let guessed = Task { await runtime.propose(title: "Guess", summary: "Must disambiguate", mutations: [.deleteEvent(handle: parseHandle(output))]) }
        let plan = await waitForPlan()
        XCTAssertEqual(plan.validation, .invalid)
        XCTAssertTrue(plan.validationError?.contains("Multiple items matched") == true)
        runtime.resolvePlan(id: plan.id, approved: false)
        _ = await guessed.value
    }

    func testCreateWaitsForApprovalUsesDefaultCalendarAndExactTimezone() async {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let draft = CalendarEventDraft(title: "Design Review", startDate: start, endDate: start.addingTimeInterval(3_600),
            isAllDay: false, calendarName: "", location: nil, notes: nil, alarmOffsets: [],
            timeZoneIdentifier: "Asia/Dubai", usedDefaultDuration: false)
        let task = Task { await runtime.propose(title: "Create", summary: "Exact time", mutations: [.createEvent(draft)]) }
        let plan = await waitForPlan()
        XCTAssertTrue(service.events.isEmpty)
        XCTAssertTrue(plan.actions[0].summary.contains("Asia/Dubai"))
        runtime.resolvePlan(id: plan.id, approved: true)
        _ = await task.value
        XCTAssertEqual(service.events.first?.calendarName, "Personal")
        XCTAssertEqual(service.events.first?.startDate, start)
        XCTAssertEqual(service.events.first?.timeZoneIdentifier, "Asia/Dubai")
    }

    func testRejectedCreateMakesNoChange() async {
        let task = Task { await runtime.propose(title: "Create", summary: "Cancel", mutations: [.createEvent(draft())]) }
        let plan = await waitForPlan()
        runtime.resolvePlan(id: plan.id, approved: false)
        _ = await task.value
        XCTAssertTrue(service.events.isEmpty)
        XCTAssertEqual(runtime.groups.first?.status, .cancelled)
    }

    func testCreateFailureNeverRecordsCompletedHistory() async {
        service.failNextMutation = true
        let task = Task { await runtime.propose(title: "Create", summary: "Failure", mutations: [.createEvent(draft())]) }
        let plan = await waitForPlan(); runtime.resolvePlan(id: plan.id, approved: true); _ = await task.value
        XCTAssertFalse(runtime.transactions.contains { $0.status == .completed })
        XCTAssertTrue(service.events.isEmpty)
    }

    func testUpdateRecordsSnapshotAndExternalChangeRefusesOverwrite() async {
        service.events = [event("event-1", title: "Project")]
        let output = await runtime.findEvents(start: Date().addingTimeInterval(-10), end: Date().addingTimeInterval(7_200))
        let handle = parseHandle(output)
        service.events[0] = event("event-1", title: "Changed Elsewhere")
        let task = Task { await runtime.propose(title: "Update", summary: "Rename", mutations: [.updateEvent(handle: handle, changes: CalendarEventChanges(title: "New"))]) }
        let plan = await waitForPlan(); runtime.resolvePlan(id: plan.id, approved: true); _ = await task.value
        XCTAssertEqual(service.events[0].title, "Changed Elsewhere")
        XCTAssertFalse(runtime.transactions.contains { $0.status == .completed })
    }

    func testSuccessfulEventUpdateRecordsPreviousSnapshotAndUndoRestoresIt() async throws {
        service.events = [event("event-1", title: "Project")]
        let handle = parseHandle(await runtime.findEvents(start: Date().addingTimeInterval(-10), end: Date().addingTimeInterval(7_200)))
        let task = Task { await runtime.propose(title: "Update", summary: "Rename", mutations: [.updateEvent(handle: handle, changes: CalendarEventChanges(title: "Design Review"))]) }
        let plan = await waitForPlan(); runtime.resolvePlan(id: plan.id, approved: true); _ = await task.value
        XCTAssertEqual(service.events[0].title, "Design Review")
        XCTAssertEqual(runtime.transactions.first?.beforeEvent?.title, "Project")
        try await runtime.undo(groupID: plan.id)
        XCTAssertEqual(service.events[0].title, "Project")
    }

    func testRecurringEventMutationIsRejectedBeforeApproval() async {
        service.events = [event("event-1", title: "Standup", recurring: true)]
        let handle = parseHandle(await runtime.findEvents(start: Date().addingTimeInterval(-10), end: Date().addingTimeInterval(7_200)))
        let task = Task { await runtime.propose(title: "Delete", summary: "Recurring", mutations: [.deleteEvent(handle: handle)]) }
        let plan = await waitForPlan()
        XCTAssertEqual(plan.validation, .invalid)
        runtime.resolvePlan(id: plan.id, approved: true)
        _ = await task.value
        XCTAssertEqual(service.events.count, 1)
    }

    func testUnknownAndExpiredHandlesAreRejected() async {
        let unknown = Task { await runtime.propose(title: "Update", summary: "Unknown", mutations: [.deleteEvent(handle: "event-fabricated")]) }
        var plan = await waitForPlan(); XCTAssertEqual(plan.validation, .invalid)
        runtime.resolvePlan(id: plan.id, approved: false); _ = await unknown.value

        runtime = ProductivityRuntime(service: service, folders: folders, files: files, store: store, logger: ActivityLogger(), handleLifetime: -1)
        service.events = [event("1")]
        let handle = parseHandle(await runtime.findEvents(start: Date().addingTimeInterval(-10), end: Date().addingTimeInterval(7_200)))
        let expired = Task { await runtime.propose(title: "Update", summary: "Expired", mutations: [.deleteEvent(handle: handle)]) }
        plan = await waitForPlan(); XCTAssertEqual(plan.validation, .invalid)
        runtime.resolvePlan(id: plan.id, approved: false); _ = await expired.value
    }

    func testDeleteIsDestructiveAndUndoRecreatesWithNewIdentity() async throws {
        service.events = [event("old-id", title: "Doctor")]
        let handle = parseHandle(await runtime.findEvents(start: Date().addingTimeInterval(-10), end: Date().addingTimeInterval(7_200)))
        let task = Task { await runtime.propose(title: "Delete", summary: "Delete", mutations: [.deleteEvent(handle: handle)]) }
        let plan = await waitForPlan()
        XCTAssertEqual(plan.highestRisk, .destructive)
        runtime.resolvePlan(id: plan.id, approved: true); _ = await task.value
        XCTAssertTrue(service.events.isEmpty)
        XCTAssertEqual(runtime.transactions.first?.beforeEvent?.eventIdentifier, "old-id")
        try await runtime.undo(groupID: plan.id)
        XCTAssertEqual(service.events.first?.title, "Doctor")
        XCTAssertNotEqual(service.events.first?.eventIdentifier, "old-id")
    }

    func testReminderCreateCompleteUndoDeleteAndRecreate() async throws {
        let create = Task { await runtime.propose(title: "Reminder", summary: "Create", mutations: [.createReminder(reminderDraft())]) }
        var plan = await waitForPlan(); runtime.resolvePlan(id: plan.id, approved: true); _ = await create.value
        XCTAssertEqual(service.reminders.count, 1)

        runtime.beginRequest()
        let output = await runtime.findReminders(start: nil, end: nil)
        let handle = parseHandle(output)
        let complete = Task { await runtime.propose(title: "Complete", summary: "Done", mutations: [.updateReminder(handle: handle, changes: ReminderChanges(completed: true))]) }
        plan = await waitForPlan(); runtime.resolvePlan(id: plan.id, approved: true); _ = await complete.value
        XCTAssertTrue(service.reminders[0].isCompleted)
        try await runtime.undo(groupID: plan.id)
        XCTAssertFalse(service.reminders[0].isCompleted)

        runtime.beginRequest()
        let refreshed = parseHandle(await runtime.findReminders(start: nil, end: nil))
        let remove = Task { await runtime.propose(title: "Delete", summary: "Delete", mutations: [.deleteReminder(handle: refreshed)]) }
        plan = await waitForPlan(); runtime.resolvePlan(id: plan.id, approved: true); _ = await remove.value
        XCTAssertTrue(service.reminders.isEmpty)
        try await runtime.undo(groupID: plan.id)
        XCTAssertEqual(service.reminders.first?.title, "Submit Report")
    }

    func testCalendarReminderPlanWaitsThenExecutesTogether() async {
        let mutations: [ProductivityMutation] = [.createEvent(draft()), .createReminder(reminderDraft())]
        let task = Task { await runtime.propose(title: "Meeting plan", summary: "Two actions", mutations: mutations) }
        let plan = await waitForPlan()
        XCTAssertTrue(service.events.isEmpty); XCTAssertTrue(service.reminders.isEmpty)
        runtime.resolvePlan(id: plan.id, approved: true); _ = await task.value
        XCTAssertEqual(service.events.count, 1); XCTAssertEqual(service.reminders.count, 1)
        XCTAssertEqual(runtime.groups.first?.actions.count, 2)
    }

    func testCrossDomainFailureRollsBackFolderInReverseOrder() async {
        service.failNextMutation = true
        let task = Task { await runtime.propose(title: "Cross domain", summary: "Folder then event",
            mutations: [.createFolder(path: "Meeting Notes"), .createEvent(draft())]) }
        let plan = await waitForPlan(); runtime.resolvePlan(id: plan.id, approved: true); _ = await task.value
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Meeting Notes").path))
        XCTAssertEqual(runtime.groups.first?.status, .rolledBack)
        XCTAssertEqual(runtime.groups.first?.actions.first?.rollback, .succeeded)
    }

    func testValidationFailureBlocksWholeCrossDomainPlan() async {
        let task = Task { await runtime.propose(title: "Invalid", summary: "No partial execution",
            mutations: [.createFolder(path: "Must Not Exist"), .deleteEvent(handle: "fabricated")]) }
        let plan = await waitForPlan(); XCTAssertEqual(plan.validation, .invalid)
        runtime.resolvePlan(id: plan.id, approved: true); _ = await task.value
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Must Not Exist").path))
    }

    func testDateOnlyReminderDoesNotInventTime() throws {
        let due = try ProductivityToolSupport.due(timestamp: nil, dateOnly: "2026-09-21", timeZoneID: "Asia/Dubai")
        XCTAssertTrue(due.1)
        XCTAssertEqual(due.2, "Asia/Dubai")
        XCTAssertNotNil(due.0)
    }

    private func waitForPlan() async -> ProductivityPlan {
        for _ in 0..<200 where runtime.pendingPlan == nil { await Task.yield() }
        return try! XCTUnwrap(runtime.pendingPlan)
    }
    private func parseHandle(_ output: String) -> String {
        let line = output.split(separator: "\n").first { $0.hasPrefix("handle=") }!
        return String(line.split(separator: "|")[0].dropFirst("handle=".count))
    }
    private func draft() -> CalendarEventDraft {
        let start = Date().addingTimeInterval(600)
        return CalendarEventDraft(title: "Hira Test Meeting", startDate: start, endDate: start.addingTimeInterval(3_600),
            isAllDay: false, calendarName: "", location: nil, notes: nil, alarmOffsets: [],
            timeZoneIdentifier: "Asia/Dubai", usedDefaultDuration: false)
    }
    private func reminderDraft() -> ReminderDraft {
        ReminderDraft(title: "Submit Report", dueDate: Date().addingTimeInterval(3_600), dueIsDateOnly: false,
            timeZoneIdentifier: "Asia/Dubai", listName: "", notes: nil, priority: 1)
    }
    private func event(_ id: String, title: String = "Meeting", start: Date = Date(), recurring: Bool = false) -> CalendarEventItem {
        CalendarEventItem(eventIdentifier: id, title: title, startDate: start, endDate: start.addingTimeInterval(3_600),
            isAllDay: false, timeZoneIdentifier: "Asia/Dubai", calendarName: "Personal", location: nil,
            notes: nil, hasRecurrence: recurring, alarmOffsets: [], lastModifiedDate: Date(timeIntervalSince1970: 1))
    }
}

@MainActor
private final class ProductivityTestFolders: FolderPermissionProviding {
    let selectedURL: URL?
    let grant: RuntimePermission
    init(root: URL) { selectedURL = root; grant = RuntimePermission(root: root) }
    func permission() throws -> RuntimePermission { grant }
}

@MainActor
private final class FakeEventKitService: EventKitServicing {
    var calendarStatus: EventKitAuthorizationState = .fullAccess
    var reminderStatus: EventKitAuthorizationState = .fullAccess
    var events: [CalendarEventItem] = []
    var reminders: [ReminderItem] = []
    var failNextMutation = false
    private var sequence = 0

    func authorizationStatus(for entity: EKEntityType) -> EventKitAuthorizationState { entity == .event ? calendarStatus : reminderStatus }
    func requestCalendarAccess() async -> EventKitAuthorizationState { calendarStatus }
    func requestReminderAccess() async -> EventKitAuthorizationState { reminderStatus }
    func writableCalendarNames() -> [String] { ["Personal", "Hira Test"] }
    func writableReminderListNames() -> [String] { ["Reminders", "Hira Test"] }
    func resolveCalendarName(_ preferred: String?) throws -> String { preferred?.isEmpty == false ? preferred! : "Personal" }
    func resolveReminderListName(_ preferred: String?) throws -> String { preferred?.isEmpty == false ? preferred! : "Reminders" }
    func fetchEvents(start: Date, end: Date, limit: Int) throws -> [CalendarEventItem] { Array(events.filter { $0.startDate < end && $0.endDate > start }.prefix(limit)) }
    func fetchReminders(start: Date?, end: Date?, state: ReminderQueryState, listName: String?, limit: Int) async throws -> [ReminderItem] {
        Array(reminders.filter { item in
            (state == .all || (state == .completed) == item.isCompleted)
                && (listName == nil || item.listName == listName)
                && (start == nil || (item.dueDate ?? .distantFuture) >= start!)
                && (end == nil || (item.dueDate ?? .distantPast) < end!)
        }.prefix(limit))
    }
    func createEvent(_ draft: CalendarEventDraft) throws -> CalendarEventItem {
        try maybeFail(); sequence += 1
        let value = CalendarEventItem(eventIdentifier: "created-event-\(sequence)", title: draft.title,
            startDate: draft.startDate, endDate: draft.endDate, isAllDay: draft.isAllDay,
            timeZoneIdentifier: draft.timeZoneIdentifier, calendarName: draft.calendarName,
            location: draft.location, notes: draft.notes, hasRecurrence: false,
            alarmOffsets: draft.alarmOffsets, lastModifiedDate: Date(timeIntervalSince1970: Double(sequence)))
        events.append(value); return value
    }
    func updateEvent(expected: CalendarEventItem, changes: CalendarEventChanges) throws -> CalendarEventItem {
        try maybeFail(); let index = try eventIndex(expected)
        let old = events[index]
        let value = CalendarEventItem(eventIdentifier: old.eventIdentifier, title: changes.title ?? old.title,
            startDate: changes.startDate ?? old.startDate, endDate: changes.endDate ?? old.endDate,
            isAllDay: changes.isAllDay ?? old.isAllDay, timeZoneIdentifier: changes.timeZoneIdentifier ?? old.timeZoneIdentifier,
            calendarName: changes.calendarName ?? old.calendarName, location: changes.location ?? old.location,
            notes: changes.notes ?? old.notes, hasRecurrence: old.hasRecurrence, alarmOffsets: old.alarmOffsets,
            lastModifiedDate: old.lastModifiedDate)
        events[index] = value; return value
    }
    func deleteEvent(expected: CalendarEventItem) throws { try maybeFail(); events.remove(at: try eventIndex(expected)) }
    func restoreEvent(_ snapshot: CalendarEventItem) throws -> CalendarEventItem {
        sequence += 1
        let value = CalendarEventItem(eventIdentifier: "recreated-event-\(sequence)", title: snapshot.title,
            startDate: snapshot.startDate, endDate: snapshot.endDate, isAllDay: snapshot.isAllDay,
            timeZoneIdentifier: snapshot.timeZoneIdentifier, calendarName: snapshot.calendarName,
            location: snapshot.location, notes: snapshot.notes, hasRecurrence: false,
            alarmOffsets: snapshot.alarmOffsets, lastModifiedDate: snapshot.lastModifiedDate)
        events.append(value); return value
    }
    func restoreEventUpdate(expectedCurrent: CalendarEventItem, to snapshot: CalendarEventItem) throws -> CalendarEventItem {
        let index = try eventIndex(expectedCurrent); events[index] = snapshot; return snapshot
    }
    func createReminder(_ draft: ReminderDraft) throws -> ReminderItem {
        try maybeFail(); sequence += 1
        let value = ReminderItem(reminderIdentifier: "created-reminder-\(sequence)", title: draft.title,
            dueDate: draft.dueDate, dueIsDateOnly: draft.dueIsDateOnly, timeZoneIdentifier: draft.timeZoneIdentifier,
            isCompleted: false, completionDate: nil, priority: draft.priority, listName: draft.listName,
            notes: draft.notes, hasRecurrence: false, lastModifiedDate: Date(timeIntervalSince1970: Double(sequence)))
        reminders.append(value); return value
    }
    func updateReminder(expected: ReminderItem, changes: ReminderChanges) throws -> ReminderItem {
        try maybeFail(); let index = try reminderIndex(expected); let old = reminders[index]
        let value = ReminderItem(reminderIdentifier: old.reminderIdentifier, title: changes.title ?? old.title,
            dueDate: changes.changesDueDate ? changes.dueDate : old.dueDate,
            dueIsDateOnly: changes.dueIsDateOnly ?? old.dueIsDateOnly,
            timeZoneIdentifier: changes.timeZoneIdentifier ?? old.timeZoneIdentifier,
            isCompleted: changes.completed ?? old.isCompleted,
            completionDate: changes.completed == true ? Date() : changes.completed == false ? nil : old.completionDate,
            priority: changes.priority ?? old.priority, listName: changes.listName ?? old.listName,
            notes: changes.notes ?? old.notes, hasRecurrence: old.hasRecurrence, lastModifiedDate: old.lastModifiedDate)
        reminders[index] = value; return value
    }
    func deleteReminder(expected: ReminderItem) throws { try maybeFail(); reminders.remove(at: try reminderIndex(expected)) }
    func restoreReminder(_ snapshot: ReminderItem) throws -> ReminderItem {
        sequence += 1
        let value = ReminderItem(reminderIdentifier: "recreated-reminder-\(sequence)", title: snapshot.title,
            dueDate: snapshot.dueDate, dueIsDateOnly: snapshot.dueIsDateOnly,
            timeZoneIdentifier: snapshot.timeZoneIdentifier, isCompleted: snapshot.isCompleted,
            completionDate: snapshot.completionDate, priority: snapshot.priority, listName: snapshot.listName,
            notes: snapshot.notes, hasRecurrence: false, lastModifiedDate: snapshot.lastModifiedDate)
        reminders.append(value); return value
    }
    func restoreReminderUpdate(expectedCurrent: ReminderItem, to snapshot: ReminderItem) throws -> ReminderItem {
        let index = try reminderIndex(expectedCurrent); reminders[index] = snapshot; return snapshot
    }
    private func eventIndex(_ expected: CalendarEventItem) throws -> Int {
        guard let index = events.firstIndex(where: { $0.eventIdentifier == expected.eventIdentifier }) else { throw EventKitServiceError.itemMissing }
        guard events[index].contentMatches(expected) else { throw EventKitServiceError.itemChanged }
        return index
    }
    private func reminderIndex(_ expected: ReminderItem) throws -> Int {
        guard let index = reminders.firstIndex(where: { $0.reminderIdentifier == expected.reminderIdentifier }) else { throw EventKitServiceError.itemMissing }
        guard reminders[index].contentMatches(expected) else { throw EventKitServiceError.itemChanged }
        return index
    }
    private func maybeFail() throws { if failNextMutation { failNextMutation = false; throw EventKitServiceError.saveFailed } }
}
