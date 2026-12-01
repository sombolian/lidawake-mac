import Foundation

@main
struct AwakePolicyTests {
    static let start = Date(timeIntervalSince1970: 1000)

    static func main() {
        graceRestartsWhenNewWorkArrives()
        missingEventsKeepTheMacAwake()
        otherHoldsWinOverCompletion()
        lateWorkCancelsCompletionWhileAnotherHoldIsActive()
        finishedJobsDoNotOverrideAgentWork()
        batteryLimitRemainsActiveWhilePendingSleepWaits()
        closesForOneSession()
        batteryBudgetAccumulatesAcrossCharging()
        manualDisarmSuppressesCurrentTriggers()
        timerDoesNotBypassPowerState()
        print("10 awake policy checks passed")
    }

    static func input(_ seconds: TimeInterval, closed: Bool = true, onAC: Bool = true,
                      battery: Int? = nil, agents: WorkState = .complete, jobs: WorkState = .complete,
                      automatic: Set<String> = [], actualHold: Bool = false) -> AwakeInputs {
        AwakeInputs(now: start.addingTimeInterval(seconds), closed: closed, onAC: onAC,
                    battery: battery, agents: agents, jobs: jobs, idleFor: 0, automatic: automatic,
                    actualHold: actualHold)
    }

    static func graceRestartsWhenNewWorkArrives() {
        var policy = AwakePolicy()
        policy.arm(.agents, untilOpen: false)
        precondition(policy.update(input(0, agents: .active)).closedHold)
        precondition(policy.update(input(5)).closedHold)
        precondition(policy.update(input(55, agents: .active)).closedHold)
        precondition(policy.update(input(60)).closedHold)
        precondition(policy.update(input(115)).closedHold)
        precondition(policy.update(input(120)).sleepReason == .agentsFinished)
    }

    static func missingEventsKeepTheMacAwake() {
        var policy = AwakePolicy()
        policy.arm(.agents, untilOpen: false)
        precondition(policy.update(input(0)).closedHold)
        precondition(policy.update(input(80)).closedHold)
        _ = policy.update(input(85, agents: .active))
        precondition(policy.update(input(200, agents: .unknown)).closedHold)
        precondition(policy.update(input(260, agents: .unknown)).closedHold)
        precondition(policy.update(input(265)).closedHold)
        precondition(policy.update(input(325)).sleepReason == .agentsFinished)
    }

    static func otherHoldsWinOverCompletion() {
        var policy = AwakePolicy()
        policy.arm(.agents, untilOpen: false)
        _ = policy.update(input(0, agents: .active, automatic: ["Remote session"]))
        _ = policy.update(input(5, automatic: ["Remote session"]))
        let stillHeld = policy.update(input(65, automatic: ["Remote session"]))
        precondition(stillHeld.closedHold && stillHeld.sleepReason == nil)
        let released = policy.update(input(66))
        precondition(!released.closedHold && released.sleepReason == .agentsFinished)
    }

    static func closesForOneSession() {
        var policy = AwakePolicy()
        policy.arm(.indefinite, untilOpen: true)
        precondition(policy.update(input(0, closed: false)).closedHold)
        precondition(policy.update(input(5)).closedHold)
        precondition(!policy.update(input(10, closed: false)).closedHold)
    }

    static func lateWorkCancelsCompletionWhileAnotherHoldIsActive() {
        var policy = AwakePolicy()
        policy.arm(.agents, untilOpen: false)
        _ = policy.update(input(0, agents: .active, automatic: ["Remote session"]))
        _ = policy.update(input(10, automatic: ["Remote session"]))
        _ = policy.update(input(70, automatic: ["Remote session"]))
        let started = policy.update(input(80, agents: .active))
        precondition(started.closedHold && started.sleepReason == nil)
    }

    static func finishedJobsDoNotOverrideAgentWork() {
        var policy = AwakePolicy()
        policy.arm(.jobs, untilOpen: false)
        _ = policy.update(input(0, agents: .active, jobs: .active))
        _ = policy.update(input(10, agents: .active))
        let working = policy.update(input(80, agents: .active))
        precondition(working.closedHold && working.sleepReason == nil)
        _ = policy.update(input(85))
        precondition(policy.update(input(145)).sleepReason == .jobsFinished)
    }

    static func batteryBudgetAccumulatesAcrossCharging() {
        var policy = AwakePolicy(batteryBudget: 15)
        policy.arm(.indefinite, untilOpen: false)
        _ = policy.update(input(0, onAC: false, battery: 90))
        _ = policy.update(input(30, onAC: false, battery: 84))
        _ = policy.update(input(60, battery: 94))
        _ = policy.update(input(90, onAC: false, battery: 94))
        precondition(policy.update(input(120, onAC: false, battery: 86)).closedHold)
        precondition(policy.update(input(130, onAC: false, battery: 85)).sleepReason == .batteryBudget)
        precondition(!policy.update(input(135, onAC: false, battery: 83)).closedHold)
    }

    static func batteryLimitRemainsActiveWhilePendingSleepWaits() {
        var policy = AwakePolicy(batteryBudget: 15)
        policy.arm(.agents, untilOpen: false)
        _ = policy.update(input(0, onAC: false, battery: 90, agents: .active, actualHold: true))
        _ = policy.update(input(10, onAC: false, battery: 85, actualHold: true))
        let pending = policy.update(input(70, onAC: false, battery: 80, actualHold: true))
        precondition(pending.sleepReason == .agentsFinished)
        let forced = policy.update(input(90, onAC: false, battery: 75, actualHold: true))
        precondition(forced.sleepReason == .batteryBudget)
    }

    static func manualDisarmSuppressesCurrentTriggers() {
        var policy = AwakePolicy()
        let recent = input(0, automatic: ["AC"])
        precondition(policy.update(recent).closedHold)
        policy.disarm(automatic: recent.automatic)
        precondition(!policy.update(input(5, automatic: ["AC"])).closedHold)
        _ = policy.update(input(10))
        precondition(policy.update(input(15, automatic: ["AC"])).closedHold)
    }

    static func timerDoesNotBypassPowerState() {
        var policy = AwakePolicy()
        policy.keepIdleAwake(until: start.addingTimeInterval(30))
        precondition(policy.update(input(5, closed: false)).idleHold)
        precondition(!policy.update(input(10, closed: true)).idleHold)
        policy.sleepAt = start.addingTimeInterval(45)
        precondition(policy.update(input(45, closed: false)).sleepReason == .timer)
    }
}
