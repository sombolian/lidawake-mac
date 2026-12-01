import Foundation

struct AgentProviderStatus: Equatable, Identifiable {
    let name: String
    var running = 0
    var waiting = 0
    var limited = 0
    var unknown = 0
    var failed = 0
    var finished = 0

    var id: String { name }
    var priority: Int {
        if waiting > 0 { return 0 }
        if running > 0 { return 1 }
        if limited > 0 { return 2 }
        if unknown > 0 { return 3 }
        if failed > 0 { return 4 }
        return 5
    }

    mutating func add(_ state: AgentRunState) {
        switch state {
        case .running: running += 1
        case .waiting: waiting += 1
        case .rateLimited: limited += 1
        case .unknown: unknown += 1
        case .failed: failed += 1
        case .finished: finished += 1
        }
    }
}

struct PanelActivity: Equatable {
    let providers: [AgentProviderStatus]
    let ongoing: [AgentRun]
    let recent: [AgentRun]
    let reliable: Bool

    init(runs: [AgentRun] = [], reliable: Bool = true, now: Date = Date()) {
        self.reliable = reliable
        let ordered = runs.sorted {
            if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
            return $0.id < $1.id
        }
        ongoing = ordered.filter { !Self.isTerminal($0.state) }.sorted {
            if Self.priority($0.state) != Self.priority($1.state) { return Self.priority($0.state) < Self.priority($1.state) }
            if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
            return $0.id < $1.id
        }
        recent = ordered.filter { Self.isTerminal($0.state) && now.timeIntervalSince($0.updatedAt) <= 3_600 }
        providers = Dictionary(grouping: ongoing + recent, by: \.provider).map { name, runs in
            var group = AgentProviderStatus(name: name)
            for run in runs { group.add(run.state) }
            return group
        }.sorted {
            if $0.priority != $1.priority { return $0.priority < $1.priority }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    private static func isTerminal(_ state: AgentRunState) -> Bool {
        state == .finished || state == .failed
    }

    private static func priority(_ state: AgentRunState) -> Int {
        switch state {
        case .waiting: return 0
        case .running: return 1
        case .rateLimited: return 2
        case .unknown: return 3
        case .failed: return 4
        case .finished: return 5
        }
    }
}

struct LidAwakeSnapshot: Equatable {
    enum Status: Equatable { case off, armed, open, cooling, stoppedForHeat, ending }

    var status: Status = .off
    var preferredMode: AwakeMode = .indefinite
    var mode: AwakeMode?
    var sessionReason: String?
    var timer: Date?
    var completion: Date?
    var openUntil: Date?
    var battery: Int?
    var pluggedIn = false
    var batteryUsed: Int?
    var batteryBudget: Int?
    var thermalState = "Normal"
    var cpuTemperature: Int?
    var batteryTemperature: Int?
    var notice: String?
    var activity: PanelActivity?
    var loadingAgents = false

    var allowsStop: Bool {
        switch status {
        case .armed, .open, .cooling, .ending: return true
        case .off, .stoppedForHeat: return false
        }
    }
}
