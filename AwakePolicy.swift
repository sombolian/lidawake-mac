import Foundation

enum WorkState {
    case active, complete, unknown
}

enum AwakeMode: String, Codable {
    case indefinite, agents, jobs, idle
}

enum SleepReason: String {
    case agentsFinished = "Agent work finished"
    case jobsFinished = "Tracked jobs finished"
    case idle = "Idle time reached"
    case batteryBudget = "Battery budget reached"
    case lowBattery = "Battery is low"
    case timer = "Sleep timer finished"
    case rateLimit = "Waiting for usage limits to reset"

    var urgent: Bool { self == .batteryBudget || self == .lowBattery }
}

struct AwakeInputs {
    let now: Date
    let closed: Bool
    let onAC: Bool
    let battery: Int?
    let agents: WorkState
    let jobs: WorkState
    let idleFor: TimeInterval
    let automatic: Set<String>
    var actualHold = false
}

enum AutoArmPause: Equatable {
    case lowBattery(Int), manualStop, externalChange, batteryBudget, timer
    case disabled, heat, permission, systemDenied
}

struct AwakeDecision {
    let closedHold: Bool
    let idleHold: Bool
    let reasons: [String]
    let sleepReason: SleepReason?
    var autoArmPause: AutoArmPause?
}

struct AwakePolicy {
    static func allowsDisplayHold(closed: Bool, lockOnLidAction: Bool) -> Bool {
        !closed || !lockOnLidAction
    }

    var batteryBudget: Int?
    static let defaultLowBatteryLimit = 15
    var lowBatteryLimit = Self.defaultLowBatteryLimit
    var idleThreshold: TimeInterval = 300
    var grace: TimeInterval = 60
    var sleepAt: Date?
    private(set) var mode: AwakeMode?
    private(set) var batteryUsed = 0
    private(set) var completionAt: Date?
    private var untilOpen = false
    private var wasClosed = false
    private var observedWork = false
    private var pendingCompletion: SleepReason?
    /// It ends by itself, so it has to know what goes on.
    var waitsForWork: Bool { mode != nil && mode != .indefinite || pendingCompletion != nil }
    private var blockedAutomatic: Set<String> = []
    private var blockReason: AutoArmPause = .manualStop
    private var previousBattery: Int?
    private(set) var openLidDeadline: Date?

    mutating func arm(_ mode: AwakeMode, untilOpen: Bool) {
        self.mode = mode
        self.untilOpen = untilOpen
        observedWork = false
        completionAt = nil
        pendingCompletion = nil
        blockedAutomatic.removeAll()
    }

    mutating func disarm(automatic: Set<String>, reason: AutoArmPause = .manualStop) {
        clearSession()
        blockedAutomatic = automatic
        blockReason = reason
    }

    private mutating func clearSession() {
        clearMode()
        openLidDeadline = nil
        sleepAt = nil
        resetBattery()
    }

    mutating func keepIdleAwake(until: Date?) {
        openLidDeadline = until ?? .distantFuture
    }

    mutating func stopIdleAwake() {
        openLidDeadline = nil
    }

    mutating func markWorkObserved() {
        observedWork = true
    }

    mutating func update(_ input: AwakeInputs) -> AwakeDecision {
        blockedAutomatic.formIntersection(input.automatic)
        let eligible = input.automatic.subtracting(blockedAutomatic)
        // Power is a live constraint. A manual stop, timer or budget instead waits
        // for the current trigger to end before allowing another automatic hold.
        let lowBattery = !input.onAC && input.battery.map { $0 <= lowBatteryLimit } == true
        let automatic = lowBattery ? [] : eligible
        let pause: AutoArmPause?
        if !eligible.isEmpty && lowBattery { pause = .lowBattery(lowBatteryLimit) }
        else if eligible.isEmpty && !blockedAutomatic.isEmpty { pause = blockReason }
        else { pause = nil }

        if wasClosed && !input.closed && untilOpen {
            clearMode()
        }
        wasClosed = input.closed

        if let deadline = openLidDeadline, input.now >= deadline {
            openLidDeadline = nil
        }

        if input.closed && (input.actualHold || mode != nil || !automatic.isEmpty) {
            updateBattery(input)
            if lowBattery {
                clearSession()
                return AwakeDecision(closedHold: false, idleHold: false, reasons: [], sleepReason: .lowBattery,
                                     autoArmPause: pause)
            }
            if let budget = batteryBudget, batteryUsed >= budget {
                return endSession(input, reason: .batteryBudget, pause: .batteryBudget)
            }
        } else {
            resetBattery()
        }

        if let deadline = sleepAt, input.now >= deadline {
            return endSession(input, reason: .timer, pause: .timer)
        }

        if input.closed {
            if let reason = pendingCompletion {
                switch reason {
                case .agentsFinished where combine(input.agents, input.jobs) != .complete:
                    reopenForWork(.agents)
                case .jobsFinished where combine(input.agents, input.jobs) != .complete:
                    reopenForWork(.jobs)
                case .idle where input.agents != .complete || input.jobs != .complete || input.idleFor < idleThreshold:
                    reopenForWork(.idle)
                default:
                    break
                }
            }
            switch mode {
            case .agents:
                let state = combine(input.agents, input.jobs)
                if readyToFinish(state, now: input.now, evidence: input.agents == .active) {
                    finishMode(.agentsFinished)
                }
            case .jobs:
                if readyToFinish(combine(input.agents, input.jobs), now: input.now, evidence: input.jobs == .active) {
                    finishMode(.jobsFinished)
                }
            case .idle:
                if input.agents == .complete, input.jobs == .complete, input.idleFor >= idleThreshold {
                    finishMode(.idle)
                }
            case .indefinite, nil:
                break
            }
        } else {
            completionAt = nil
            if mode == .agents, input.agents == .active { observedWork = true }
            if mode == .jobs, input.jobs == .active { observedWork = true }
        }

        var reasons = automatic.sorted()
        if let mode { reasons.insert(label(for: mode), at: 0) }
        let idleHold = openLidDeadline != nil && !input.closed
        if idleHold { reasons.append("Open-lid keep awake") }
        let closedHold = mode != nil || !automatic.isEmpty
        let reason = input.closed && !closedHold ? pendingCompletion : nil
        if reason != nil { pendingCompletion = nil }
        return AwakeDecision(closedHold: closedHold, idleHold: idleHold, reasons: reasons, sleepReason: reason,
                             autoArmPause: closedHold ? nil : pause)
    }

    mutating func sleepForReset() -> AwakeDecision {
        clearSession()
        return AwakeDecision(closedHold: false, idleHold: false, reasons: [], sleepReason: .rateLimit)
    }

    private mutating func updateBattery(_ input: AwakeInputs) {
        guard !input.onAC, let percent = input.battery else {
            previousBattery = nil
            return
        }
        if let previousBattery, percent < previousBattery {
            batteryUsed += previousBattery - percent
        }
        previousBattery = percent
    }

    private mutating func resetBattery() {
        previousBattery = nil
        batteryUsed = 0
    }

    private func combine(_ agent: WorkState, _ job: WorkState) -> WorkState {
        if agent == .active || job == .active { return .active }
        if agent == .unknown || job == .unknown { return .unknown }
        return .complete
    }

    private mutating func readyToFinish(_ state: WorkState, now: Date, evidence: Bool) -> Bool {
        if evidence { observedWork = true }
        guard observedWork, state == .complete else {
            completionAt = nil
            return false
        }
        if completionAt == nil { completionAt = now.addingTimeInterval(grace) }
        return completionAt.map { now >= $0 } ?? false
    }

    private mutating func finishMode(_ reason: SleepReason) {
        let endsOnOpen = untilOpen
        clearMode()
        untilOpen = endsOnOpen
        pendingCompletion = reason
    }

    mutating func reopenForWork(_ mode: AwakeMode) {
        self.mode = mode
        pendingCompletion = nil
        completionAt = nil
        observedWork = true
    }

    private mutating func clearMode() {
        mode = nil
        untilOpen = false
        observedWork = false
        completionAt = nil
        pendingCompletion = nil
    }

    private mutating func endSession(_ input: AwakeInputs, reason: SleepReason, pause: AutoArmPause) -> AwakeDecision {
        disarm(automatic: input.automatic, reason: pause)
        return AwakeDecision(closedHold: false, idleHold: false, reasons: [], sleepReason: reason,
                             autoArmPause: input.automatic.isEmpty ? nil : pause)
    }

    private func label(for mode: AwakeMode) -> String {
        switch mode {
        case .indefinite: return "Lid-closed keep awake"
        case .agents: return "Finish agent work"
        case .jobs: return "Finish tracked jobs"
        case .idle: return "Wait for idle"
        }
    }
}
