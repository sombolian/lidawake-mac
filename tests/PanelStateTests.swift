import Foundation

@main
enum PanelStateTests {
    static func main() {
        let now = Date()
        let running = AgentRun(id: "1", provider: "Codex", state: .running, updatedAt: now)
        let inactive = [AgentRunState.waiting, .finished, .unknown, .failed, .rateLimited(reset: nil)]
        let history = inactive.enumerated().map {
            AgentRun(id: String($0.offset), provider: "Claude Code", state: $0.element, updatedAt: now)
        }
        let closed = AgentActivity(runs: history + [running], openProviders: [])
        precondition(closed.providers.isEmpty && !closed.isRunning, "Closed agents must disappear even with old starts")
        let idle = AgentActivity(runs: [], openProviders: ["Codex"])
        precondition(idle.providers.count == 1 && !idle.isRunning && idle.providers[0].label == "Not running")
        let active = AgentActivity(runs: history + [running, running], openProviders: ["Codex", "Claude Code"])
        precondition(active.isRunning && active.providers.count == 2)
        precondition(active.providers[0].name == "Codex" && active.providers[0].label == "Running")
        precondition(active.providers[1].name == "Claude Code" && active.providers[1].label == "Not running")
        let stopped = AgentActivity(runs: history, openProviders: ["Claude Code"])
        precondition(!stopped.isRunning && stopped.providers.count == 1, "Waiting and old runs must release auto-arm")
        precondition(active.disabledReason(autoArm: false, showAgents: true) == .disabled)
        precondition(active.disabledReason(autoArm: true, showAgents: true) == nil)
        precondition(closed.disabledReason(autoArm: false, showAgents: true) == nil)
        precondition(active.disabledReason(autoArm: false, showAgents: false) == nil)
        let low = AutoArmPause.lowBattery(15)
        precondition(low.detail.contains("15%") && low.detail.localizedCaseInsensitiveContains("plug in"))
        precondition(AutoArmPause.manualStop.detail != low.detail)
        print("Agent visibility, running state and auto-arm explanation checks passed")
    }
}
