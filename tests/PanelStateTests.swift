import Foundation

@main
enum PanelStateTests {
    static func main() {
        let now = Date(timeIntervalSince1970: 1800000000)
        let runs = [
            AgentRun(id: "1", provider: "Codex", state: .finished, updatedAt: now),
            AgentRun(id: "2", provider: "Codex", state: .finished, updatedAt: now),
            AgentRun(id: "3", provider: "Codex", state: .running, updatedAt: now),
            AgentRun(id: "4", provider: "Codex", state: .waiting, updatedAt: now),
            AgentRun(id: "5", provider: "Claude Code", state: .finished, updatedAt: now),
            AgentRun(id: "6", provider: "Claude Code", state: .finished, updatedAt: now.addingTimeInterval(-3601)),
            AgentRun(id: "7", provider: "Codex", state: .unknown, updatedAt: now.addingTimeInterval(-7200))
        ]
        let overview = PanelActivity(runs: runs, reliable: true, now: now)
        precondition(overview.providers.map(\.name) == ["Codex", "Claude Code"])
        precondition(overview.providers[0].running == 1)
        precondition(overview.providers[0].waiting == 1)
        precondition(overview.providers[0].finished == 2)
        precondition(overview.providers[0].unknown == 1)
        precondition(overview.providers[1].finished == 1)
        precondition(overview.ongoing.map(\.id) == ["4", "3", "7"])
        precondition(overview.recent.map(\.id) == ["1", "2", "5"])
        precondition(PanelActivity(runs: [], reliable: false, now: now).providers.isEmpty)
        print("Panel activity grouping and history checks passed")
    }
}
