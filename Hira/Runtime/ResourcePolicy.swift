import Foundation

enum ResourceMode: String, Sendable, Codable {
    case performance
    case balanced
    case batterySaver
}

enum ResourceWorkKind: Sendable {
    case interactive
    case utility
    case background
}

enum HiraThermalState: Int, Sendable, Codable, Comparable {
    case nominal
    case fair
    case serious
    case critical

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

struct ResourceConditions: Sendable, Equatable {
    var lowPowerMode: Bool
    var thermalState: HiraThermalState
}

struct ResourceDecision: Sendable, Equatable {
    let mode: ResourceMode
    let recommendedConcurrency: Int
    let allowHeavyWork: Bool
    let allowOptionalAnalysis: Bool
    let shouldPauseExpensiveWork: Bool
    let isLowPowerMode: Bool
    let thermalState: HiraThermalState
}

/// Central, event-driven authority for expensive work. It never polls.
final class ResourcePolicy: @unchecked Sendable {
    static let shared = ResourcePolicy()
    typealias StateReader = @Sendable () -> ResourceConditions

    private let lock = NSLock()
    private let reader: StateReader
    private let center: NotificationCenter?
    private let preferredMode: ResourceMode
    private var conditions: ResourceConditions
    private var observers: [NSObjectProtocol] = []

    init(center: NotificationCenter? = .default, preferredMode: ResourceMode = .balanced,
         reader: @escaping StateReader = ResourcePolicy.systemConditions) {
        self.center = center
        self.preferredMode = preferredMode
        self.reader = reader
        conditions = reader()
        guard let center else { return }
        let names: [Notification.Name] = [ProcessInfo.thermalStateDidChangeNotification, .NSProcessInfoPowerStateDidChange]
        observers = names.map { name in
            center.addObserver(forName: name, object: ProcessInfo.processInfo, queue: nil) { [weak self] _ in
                self?.refresh()
            }
        }
    }

    deinit {
        if let center { observers.forEach(center.removeObserver) }
    }

    func refresh() { lock.withLock { conditions = reader() } }

    func decision(for work: ResourceWorkKind, userInitiated: Bool = true) -> ResourceDecision {
        Self.decision(for: lock.withLock { conditions }, work: work, userInitiated: userInitiated,
                      preferredMode: preferredMode)
    }

    var currentMode: ResourceMode { decision(for: .utility).mode }
    var recommendedConcurrency: Int { decision(for: .utility).recommendedConcurrency }
    var allowHeavyWork: Bool { decision(for: .utility).allowHeavyWork }
    var allowOptionalAnalysis: Bool { decision(for: .background, userInitiated: false).allowOptionalAnalysis }
    var shouldPauseExpensiveWork: Bool { decision(for: .background, userInitiated: false).shouldPauseExpensiveWork }
    var isLowPowerMode: Bool { lock.withLock { conditions.lowPowerMode } }
    var thermalState: HiraThermalState { lock.withLock { conditions.thermalState } }

    static func decision(for conditions: ResourceConditions, work: ResourceWorkKind,
                         userInitiated: Bool = true, preferredMode: ResourceMode = .balanced) -> ResourceDecision {
        let mode: ResourceMode = conditions.lowPowerMode || conditions.thermalState >= .serious ? .batterySaver : preferredMode
        let concurrency: Int
        switch (mode, conditions.thermalState) {
        case (.batterySaver, _): concurrency = 1
        case (_, .critical), (_, .serious): concurrency = 1
        case (_, .fair): concurrency = 2
        case (.performance, _), (.balanced, _): concurrency = 4
        }
        let optionalAllowed = mode != .batterySaver && conditions.thermalState < .serious
        let pause = conditions.thermalState == .critical && !userInitiated && work != .interactive
        return ResourceDecision(mode: mode, recommendedConcurrency: concurrency,
            allowHeavyWork: !pause, allowOptionalAnalysis: optionalAllowed,
            shouldPauseExpensiveWork: pause, isLowPowerMode: conditions.lowPowerMode,
            thermalState: conditions.thermalState)
    }

    private static func systemConditions() -> ResourceConditions {
        let info = ProcessInfo.processInfo
        let thermal: HiraThermalState
        switch info.thermalState {
        case .nominal: thermal = .nominal
        case .fair: thermal = .fair
        case .serious: thermal = .serious
        case .critical: thermal = .critical
        @unknown default: thermal = .serious
        }
        return ResourceConditions(lowPowerMode: info.isLowPowerModeEnabled, thermalState: thermal)
    }
}
