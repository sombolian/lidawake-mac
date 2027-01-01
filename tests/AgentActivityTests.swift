import Foundation

@main
enum AgentActivityTests {
    static func main() {
        do {
            // Walking through the folders, and with macOS telling what changes in them.
            for watches in [false, true] {
                Fixture.watches = watches
                try tracksOverlappingCodexTurns()
                try holdsForCodexChildUntilItsOwnCompletion()
                try keepsNestedClaudeAgentsAndJobsIndependent()
                try reportsConfirmedWaitingAndRateLimits()
                try handlesPartialWritesAndRestart()
                try keepsKnownWorkWhenCompletionIsMissing()
                try usesOnlyConfirmedCodexQuotaAndResumeIdentity()
                try keepsAnUncertainRolloutUnreliableUntilTerminalEvidence()
                try resolvesChildEvidenceAcrossRetention()
                try detectsAnInPlaceRewrite()
                try detectsProgressWhenStartingMidTurn()
            }
            try seesWhatWalkingSees()
            try savesSeldomAndBeforeQuitting()
            try answersChangeWithTime()
            print("25 agent activity tests passed")
        } catch {
            FileHandle.standardError.write(Data("Agent activity test failed: \(error)\n".utf8))
            exit(1)
        }
    }

    static func tracksOverlappingCodexTurns() throws {
        let f = try Fixture()
        try f.codex("root", [
            codexEvent("task_started", "turn-a", second: 1),
            codexEvent("task_started", "turn-b", second: 2),
            codexEvent("task_complete", "turn-a", second: 3)
        ])
        let runs = f.monitor.scan(now: f.now).runs
        try expect(runs.count == 2 && runs.allSatisfy { $0.provider == "Codex" }, "Both Codex turns should remain independently visible")
        try expect(runs.contains { $0.state == .running } && runs.contains { $0.state == .finished }, "A finished turn must not settle an overlapping turn")
    }

    static func holdsForCodexChildUntilItsOwnCompletion() throws {
        let f = try Fixture()
        let spawn = """
        {"timestamp":"2026-12-02T01:00:02Z","type":"event_msg","payload":{"type":"item_completed","turn_id":"parent-turn","item":{"type":"SubAgentActivity","kind":"started","agent_thread_id":"child"}}}
        """
        try f.codex("root", [
            codexEvent("task_started", "parent-turn", second: 1), spawn,
            codexEvent("task_complete", "parent-turn", second: 3)
        ])
        try expect(f.monitor.scan(now: f.now).runs.count(of: .unknown) == 1, "A referenced child without a visible log must hold")
        try f.codex("child", [codexEvent("task_started", "child-turn", second: 4)], parent: "root")
        let seen = f.monitor.scan(now: f.now)
        try expect(seen.runs.count(of: .running) == 1 && seen.runs.count(of: .unknown) == 0, "The child rollout should resolve the placeholder")
        try f.append(codexEvent("task_complete", "child-turn", second: 5), to: f.codexPath("child"))
        try expect(f.monitor.scan(now: f.now).runs.count(of: .finished) == 2, "The child’s own finish should release its hold")
        try f.append(codexEvent("task_started", "resumed-turn", second: 6), to: f.codexPath("child"))
        try expect(f.monitor.scan(now: f.now).runs.count(of: .running) == 1, "Resuming a child creates new work")
        try f.append(spawn.replacingOccurrences(of: "01:00:02", with: "01:00:07").replacingOccurrences(of: "started", with: "interacted"), to: f.codexPath("root"))
        try expect(f.monitor.scan(now: f.now).runs.count(of: .unknown) == 0, "A parent message must not create a second hold for a visible, running child")
    }

    static func keepsNestedClaudeAgentsAndJobsIndependent() throws {
        let f = try Fixture()
        let launch = """
        {"timestamp":"2026-12-02T01:00:02Z","type":"user","sessionId":"root","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"tool"}]},"toolUseResult":{"backgroundTaskId":"local-job","stdout":"private fixture output"}}
        """
        try f.write([claude("user", second: 1), launch, claude("assistant", reason: "end_turn", second: 5)], to: f.claudePath("root"))
        try f.write([claude("assistant", reason: "end_turn", second: 3)], to: f.claudePath("root/subagents/agent-a"))
        try f.write([claude("assistant", reason: "tool_use", second: 4)], to: f.claudePath("root/subagents/agent-a/subagents/agent-b"))
        let first = f.monitor.scan(now: f.now)
        try expect(first.runs.count(of: .running) == 2 && first.runs.count(of: .finished) == 2, "The detached job and nested Claude child must hold independently")
        let notification = #"""
        {"timestamp":"2026-12-02T01:00:06Z","type":"user","sessionId":"root","origin":{"kind":"task-notification"},"message":{"role":"user","content":"<task-notification>\n<task-id>local-job</task-id>\n<status>failed</status>\n<summary>private fixture output</summary>\n</task-notification>"}}
        """#
        try f.append(notification, to: f.claudePath("root"))
        try f.append(claude("user", second: 7), to: f.claudePath("root/subagents/agent-a"))
        let resumed = f.monitor.scan(now: f.now)
        try expect(resumed.runs.count(of: .failed) == 1 && resumed.runs.count(of: .running) == 2 && resumed.runs.count(of: .finished) == 1, "A background failure and resumed child must each update their own status")
    }

    static func reportsConfirmedWaitingAndRateLimits() throws {
        let f = try Fixture()
        let ask = """
        {"timestamp":"2026-12-02T01:00:02Z","type":"assistant","sessionId":"root","message":{"stop_reason":"tool_use","content":[{"type":"tool_use","id":"ask","name":"AskUserQuestion","input":{"question":"private fixture question"}}]}}
        """
        let answer = """
        {"timestamp":"2026-12-02T01:00:03Z","type":"user","sessionId":"root","message":{"content":[{"type":"tool_result","tool_use_id":"ask","content":"private fixture answer"}]}}
        """
        try f.write([claude("user", second: 1), ask], to: f.claudePath("root"))
        try expect(f.monitor.scan(now: f.now).runs.count(of: .waiting) == 1, "A recorded question should wait for its tool result")
        try f.append(answer, to: f.claudePath("root"))
        try expect(f.monitor.scan(now: f.now).runs.count(of: .running) == 1, "A matching tool result should resume the turn")
        let limit = """
        {"timestamp":"2026-12-02T01:00:04Z","type":"assistant","sessionId":"root","isApiErrorMessage":true,"apiErrorType":"rate_limit_error","apiErrorStatus":429,"quotaLimits":{"status":"rejected","resetsAt":1796176800},"message":{"stop_reason":"stop_sequence"}}
        """
        try f.append(limit, to: f.claudePath("root"))
        try expect(f.monitor.scan(now: f.now).runs.count(of: .rateLimited(reset: Date(timeIntervalSince1970: 1796176800))) == 1, "Only the provider reset should be returned")
        let allowedQuota = limit.replacingOccurrences(of: "rejected", with: "allowed")
        try f.append(allowedQuota, to: f.claudePath("root"))
        try expect(f.monitor.scan(now: f.now).runs.count(of: .rateLimited(reset: nil)) == 1, "Allowed quota resets must not schedule a wake for an unrelated Claude API throttle")
        try f.append(claude("user", second: 5), to: f.claudePath("root"))
        try expect(f.monitor.scan(now: f.now).runs.count(of: .running) == 1, "A retry must replace the blocked Claude turn")
        let approval = """
        {"timestamp":"2026-12-02T01:00:06Z","type":"event_msg","payload":{"type":"exec_approval_request","turn_id":"codex-turn","call_id":"approval"}}
        """
        try f.codex("root", [codexEvent("task_started", "codex-turn", second: 5), approval])
        try expect(f.monitor.scan(now: f.now).runs.count(of: .waiting) == 1, "Recognized Codex approval metadata should surface when recorded")
        let wrongResult = """
        {"timestamp":"2026-12-02T01:00:07Z","type":"response_item","payload":{"type":"function_call_output","call_id":"other"}}
        """
        try f.append(wrongResult, to: f.codexPath("root"))
        try expect(f.monitor.scan(now: f.now).runs.count(of: .waiting) == 1, "An unrelated tool reply cannot resolve a pending request")
        let checkpoint = try String(contentsOf: f.checkpoint, encoding: .utf8)
        try expect(!checkpoint.contains("private fixture"), "The checkpoint must never serialize prompt text or tool answers")
    }

    static func handlesPartialWritesAndRestart() throws {
        let f = try Fixture()
        try f.codex("root", [codexEvent("task_started", "partially-written", second: 1)])
        let complete = codexEvent("task_complete", "partially-written", second: 2)
        let split = complete.index(complete.startIndex, offsetBy: 40)
        try f.append(String(complete[..<split]), to: f.codexPath("root"), newline: false)
        let partial = f.monitor.scan(now: f.now)
        try expect(!partial.reliable && partial.runs.count(of: .running) == 1, "A trailing partial line must not settle known work")
        try f.append(String(complete[split...]), to: f.codexPath("root"))
        let afterAppend = f.monitor.scan(now: f.now)
        try expect(afterAppend.reliable && afterAppend.runs.count(of: .finished) == 1, "A completed line must be processed on the following scan")
        try FileManager.default.removeItem(at: f.codexPath("root"))
        try f.codex("root", [codexEvent("task_started", "replaced-file", second: 4)])
        let afterRotation = f.monitor.scan(now: f.now)
        try expect(afterRotation.reliable && afterRotation.runs.count(of: .running) == 1, "Replacing a rollout must reset its cursor")
        let freshMonitor = AgentActivityMonitor(claudeProjects: f.claudeRoot, codexSessions: f.codexRoot, checkpoint: f.checkpoint)
        try FileManager.default.removeItem(at: f.codexPath("root"))
        let afterRestart = freshMonitor.scan(now: f.now.addingTimeInterval(90_000))
        try expect(afterRestart.runs.count(of: .unknown) == 1, "Unknown work must survive a restart after its source has disappeared")
        let contents = try String(contentsOf: f.checkpoint, encoding: .utf8)
        try expect(!contents.contains("private fixture") && !contents.contains(f.directory.path), "The checkpoint must contain only minimal activity metadata")
    }

    static func keepsKnownWorkWhenCompletionIsMissing() throws {
        let f = try Fixture()
        try f.write([claude("user", second: 1), claude("assistant", reason: "tool_use", second: 2)], to: f.claudePath("root"))
        try expect(f.monitor.scan(now: f.now).runs.count(of: .running) == 1, "The adapter should recognize work before it grows stale")
        let stale = f.monitor.scan(now: f.now.addingTimeInterval(7_200))
        try expect(stale.runs.count(of: .unknown) == 1, "An old start without a finish must retain an unknown hold")
        try f.append("{}", to: f.claudePath("root"))
        try expect(f.monitor.scan(now: f.now).runs.count(of: .finished) == 0, "An unrecognized row cannot stand in for completion")
    }

    static func usesOnlyConfirmedCodexQuotaAndResumeIdentity() throws {
        let f = try Fixture()
        let root = "1b3ad680-0045-403d-a4ae-07c8ac0eeb2f"
        let quota = """
        {"timestamp":"2026-12-02T01:00:02Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":100,"resets_at":1796176800},"secondary":{"used_percent":10,"resets_at":1796180400}}}}
        """
        try f.codex(root, [codexEvent("task_started", "first", second: 1), quota])
        let normal = f.monitor.scan(now: f.now)
        try expect(normal.runs.count(of: .running) == 1, "A quota snapshot alone does not prove an exhausted turn")
        let error = """
        {"timestamp":"2026-12-02T01:00:03Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"first","error":{"codex_error_info":"UsageLimitExceeded","message":"private error"}}}
        """
        let confirmedQuota = quota.replacingOccurrences(of: "01:00:02", with: "01:00:04")
            .replacingOccurrences(of: "rate_limits\":{", with: "rate_limits\":{\"rate_limit_reached_type\":\"rate_limit_reached\",")
        try f.append(error, to: f.codexPath(root))
        let limited = f.monitor.scan(now: f.now)
        try expect(limited.runs.count(of: .rateLimited(reset: nil)) == 1, "Only a confirmed limit is actionable and reset can be unavailable")
        try f.append(confirmedQuota, to: f.codexPath(root))
        let eligible = f.monitor.scan(now: f.now)
        try expect(eligible.runs.count(of: .rateLimited(reset: Date(timeIntervalSince1970: 1796176800))) == 1, "The explicitly exhausted limit should report its own reset")
        try expect(eligible.runs.first?.sessionID == root, "The verified root header determines the resume identity")
        let child = "478bc2aa-9ca7-4075-96fd-d896ff96c3c8"
        try f.codex(child, [codexEvent("task_started", "child", second: 5)], parent: root)
        try expect(f.monitor.scan(now: f.now).runs.first?.sessionID == nil, "A Codex subagent is ineligible for CLI root resume")
        try f.append(codexEvent("task_started", "retry", second: 6), to: f.codexPath(root))
        let retry = f.monitor.scan(now: f.now)
        try expect(!retry.runs.contains { if case .rateLimited = $0.state { true } else { false } }, "A new root turn releases a superseded retry hold")
    }

    static func keepsAnUncertainRolloutUnreliableUntilTerminalEvidence() throws {
        let f = try Fixture()
        try f.codex("root", [
            codexEvent("task_started", "turn", second: 1),
            "{unparseable}",
            """
            {"timestamp":"2026-12-02T01:00:02Z","type":"event_msg","payload":{"type":"agent_message"}}
            """
        ])
        try expect(!f.monitor.scan(now: f.now).reliable, "Intermediate progress cannot fill a corrupt gap")
        try f.append(codexEvent("task_complete", "turn", second: 3), to: f.codexPath("root"))
        try expect(f.monitor.scan(now: f.now).reliable, "A subsequent explicit terminal event can settle the gap")
    }

    static func resolvesChildEvidenceAcrossRetention() throws {
        let f = try Fixture()
        let spawn = """
        {"timestamp":"2026-12-02T01:00:01Z","type":"event_msg","payload":{"type":"item_completed","turn_id":"parent-turn","item":{"type":"SubAgentActivity","kind":"started","agent_thread_id":"child"}}}
        """
        try f.codex("root", [spawn, codexEvent("task_complete", "parent-turn", second: 3)])
        try f.codex("child", [codexEvent("task_complete", "child-turn", second: 2)], parent: "root")
        try expect(f.monitor.scan(now: f.now).runs.count(of: .unknown) == 0, "Observed child completion resolves its placeholder")
        try expect(f.monitor.scan(now: f.now.addingTimeInterval(90_000)).runs.isEmpty, "A resolved placeholder must never reappear after terminal retention")
        try expect(f.monitor.scan(now: f.now.addingTimeInterval(90_100)).runs.isEmpty, "Retiring child history must preserve the resolved dependency")
    }

    static func detectsProgressWhenStartingMidTurn() throws {
        let f = try Fixture()
        let padding = String(repeating: " ", count: 1_048_600)
        let progress = codexEvent("item_completed", "long-turn", second: 2)
        try f.codex("root", [codexEvent("task_started", "long-turn", second: 1), padding, progress])
        let snapshot = f.monitor.scan(now: f.now)
        try expect(snapshot.runs.count(of: .running) == 1, "LidAwake launched mid-turn should recognize live Codex progress outside the start window")
        try f.append(codexEvent("task_complete", "long-turn", second: 3), to: f.codexPath("root"))
        try f.append(codexEvent("item_completed", "long-turn", second: 4), to: f.codexPath("root"))
        let settled = f.monitor.scan(now: f.now)
        try expect(settled.runs.count(of: .running) == 0, "Late progress must not reopen completed turns")
    }

    static func detectsAnInPlaceRewrite() throws {
        let f = try Fixture()
        try f.write([claude("assistant", reason: "end_turn", second: 1)], to: f.claudePath("root"))
        try expect(f.monitor.scan(now: f.now).runs.count(of: .finished) == 1, "The original journal ended")
        let path = f.claudePath("root")
        let updated = claude("assistant", reason: "tool_use", second: 2)
        precondition(updated.utf8.count == claude("assistant", reason: "end_turn", second: 1).utf8.count)
        let handle = try FileHandle(forWritingTo: path)
        try handle.write(contentsOf: Data((updated + "\n").utf8))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: f.now.addingTimeInterval(1)], ofItemAtPath: path.path)
        try expect(f.monitor.scan(now: f.now).runs.count(of: .running) == 1, "A same-size journal rewrite must reset the cursor")
        try FileManager.default.removeItem(at: path)
        try expect(f.monitor.scan(now: f.now).runs.count(of: .unknown) == 1, "A recently observed run becomes uncertain when its journal disappears")
    }

    /// Whatever happens in the folders, both ways must give the same answer.
    static func seesWhatWalkingSees() throws {
        Fixture.watches = true
        let f = try Fixture(), files = FileManager.default
        let walking = AgentActivityMonitor(claudeProjects: f.claudeRoot, codexSessions: f.codexRoot)
        func same(_ step: String, runs: Int? = nil, after seconds: TimeInterval = 0) throws {
            Fixture.settle()
            let now = f.now.addingTimeInterval(seconds), a = f.monitor.scan(now: now), b = walking.scan(now: now)
            try expect(a.runs == b.runs && a.reliable == b.reliable, step + ": \(a.runs.count) and \(b.runs.count) runs")
            if let runs { try expect(a.runs.count == runs, step + ": \(a.runs.count) runs") }
        }
        try same("empty folders", runs: 0)
        try f.write([claude("user", second: 1)], to: f.claudePath("one"))
        try same("a new journal in a new folder", runs: 1)

        // Open for as long as the agent works. macOS says nothing about it until it is closed.
        let open = try FileHandle(forWritingTo: f.claudePath("one"))
        try open.seekToEnd()
        try open.write(contentsOf: Data((claude("assistant", reason: "end_turn", second: 2) + "\n").utf8))
        try f.touch(f.claudePath("one"))
        try same("a journal that stays open")
        try expect(f.monitor.scan(now: f.now).runs.count(of: .finished) == 1, "What is written to an open journal counts at once")
        try open.close()

        // Written elsewhere and then put into place, so that no file in it is announced.
        let outside = f.directory.appendingPathComponent("outside")
        try f.write([claude("user", second: 3)], to: outside.appendingPathComponent("deep/two.jsonl"))
        try files.moveItem(at: outside, to: f.claudeRoot.appendingPathComponent("moved"))
        try same("a folder that moved in", runs: 2)
        try files.moveItem(at: f.claudeRoot.appendingPathComponent("moved"), to: f.claudeRoot.appendingPathComponent("renamed"))
        try same("a folder with another name", runs: 2)

        try f.write([claude("user", second: 3)], to: f.claudeRoot.appendingPathComponent("project/.hidden.jsonl"))
        try f.write([claude("user", second: 3)], to: f.claudeRoot.appendingPathComponent(".secret/three.jsonl"))
        try files.createSymbolicLink(at: f.claudeRoot.appendingPathComponent("project/link.jsonl"), withDestinationURL: f.claudePath("one"))
        try f.write(["text"], to: f.claudeRoot.appendingPathComponent("project/notes.txt"))
        try same("hidden files, links and other files", runs: 2)

        try files.removeItem(at: f.claudeRoot.appendingPathComponent("renamed"))
        try same("a folder that is gone")
        // Nobody has written to it for more than a day, and then somebody does.
        let old = f.claudePath("old")
        try f.write([claude("user", second: 1)], to: old)
        try files.setAttributes([.modificationDate: f.now.addingTimeInterval(-200_000)], ofItemAtPath: old.path)
        try same("an old journal")
        let reopened = try FileHandle(forWritingTo: old)
        try reopened.seekToEnd()
        try reopened.write(contentsOf: Data((claude("user", second: 8) + "\n").utf8))
        try f.touch(old)
        try same("an old journal that is used again", after: JournalIndex.oldInterval + 1)
        try reopened.close()

        try files.removeItem(at: f.codexRoot)
        try same("one provider is gone")
        try f.codex("late", [codexEvent("task_started", "turn", second: 5)])
        try same("and comes back")
        try expect(f.monitor.scan(now: f.now).runs.contains { $0.provider == "Codex" && $0.state == .running }, "A provider that is installed later is seen")
        try files.removeItem(at: f.claudeRoot)
        try Data().write(to: f.claudeRoot)
        try same("a file where the folder was")
        try expect(!f.monitor.scan(now: f.now).reliable, "A file is no folder to rely on")
    }

    static func savesSeldomAndBeforeQuitting() throws {
        let f = try Fixture()
        let monitor = AgentActivityMonitor(claudeProjects: f.claudeRoot, codexSessions: f.codexRoot, checkpoint: f.checkpoint, checkpointInterval: 30)
        func saved() throws -> String { try String(contentsOf: f.checkpoint, encoding: .utf8) }
        try f.write([claude("user", second: 1)], to: f.claudePath("one"))
        _ = monitor.scan(now: f.now)
        let first = try saved()
        try expect(first.contains("claude:one"), "The first answer is kept at once")
        try f.write([claude("user", second: 2)], to: f.claudePath("two"))
        _ = monitor.scan(now: f.now.addingTimeInterval(3))
        try expect(try saved() == first, "A few seconds later nothing is written")
        _ = monitor.scan(now: f.now.addingTimeInterval(31))
        try expect(try saved().contains("claude:two"), "Half a minute later it is, although nothing else has changed")
        try f.write([claude("user", second: 3)], to: f.claudePath("three"))
        _ = monitor.scan(now: f.now.addingTimeInterval(34))
        monitor.finish()
        try expect(try saved().contains("claude:three"), "Quitting loses nothing")
    }

    /// The same files, and the same answer, until the time changes it.
    static func answersChangeWithTime() throws {
        Fixture.watches = true
        let f = try Fixture()
        try f.write([claude("user", second: 1)], to: f.claudePath("one"))
        try f.write([claude("assistant", reason: "end_turn", second: 1)], to: f.claudePath("two"))
        let begun = ISO8601DateFormatter().date(from: "2026-12-02T01:00:01Z")!
        func counts(_ seconds: TimeInterval) -> [Int] {
            let runs = f.monitor.scan(now: begun.addingTimeInterval(seconds)).runs
            return [runs.count(of: .running), runs.count(of: .unknown), runs.count(of: .finished)]
        }
        for (seconds, expected) in [(8.0, [1, 0, 1]), (1_799, [1, 0, 1]), (1_800, [0, 1, 1]), (3_600, [0, 1, 1]), (3_601, [0, 1, 0])] {
            try expect(counts(seconds) == expected, "After \(seconds) s: \(counts(seconds))")
        }
    }

    static func expect(_ value: Bool, _ failure: String) throws {
        if !value { throw TestFailure(failure) }
    }

    static func codexEvent(_ type: String, _ turn: String, second: Int) -> String {
        """
        {"timestamp":"2026-12-02T01:00:0\(second)Z","type":"event_msg","payload":{"type":"\(type)","turn_id":"\(turn)"}}
        """
    }

    static func claude(_ type: String, reason: String = "", second: Int) -> String {
        """
        {"timestamp":"2026-12-02T01:00:0\(second)Z","type":"\(type)","sessionId":"root","message":{"role":"\(type)","stop_reason":"\(reason)","content":"private fixture text"}}
        """
    }
}

private struct TestFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

private extension Array where Element == AgentRun {
    func count(of state: AgentRunState) -> Int {
        filter { $0.state == state }.count
    }
}

private final class Fixture {
    let now = ISO8601DateFormatter().date(from: "2026-12-02T01:00:09Z")!
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var claudeRoot: URL { directory.appendingPathComponent("claude", isDirectory: true) }
    var codexRoot: URL { directory.appendingPathComponent("codex", isDirectory: true) }
    var checkpoint: URL { directory.appendingPathComponent("activity.json") }
    static var watches = false
    /// Until what was written has arrived at the service that tells about it.
    static func settle() { if watches { Thread.sleep(forTimeInterval: 0.12) } }
    lazy var monitor = AgentActivityMonitor(claudeProjects: claudeRoot, codexSessions: codexRoot, checkpoint: checkpoint, watches: Self.watches)

    init() throws {
        try FileManager.default.createDirectory(at: claudeRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: codexRoot, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    func claudePath(_ name: String) -> URL {
        claudeRoot.appendingPathComponent("project/\(name).jsonl")
    }

    func codexPath(_ name: String) -> URL {
        codexRoot.appendingPathComponent("2026/12/02/rollout-\(name).jsonl")
    }

    func codex(_ name: String, _ lines: [String], parent: String? = nil) throws {
        let source = parent.map { """
        {"subagent":{"thread_spawn":{"parent_thread_id":"\($0)","depth":1}}}
        """ } ?? #""vscode""#
        let metadata = """
        {"timestamp":"2026-12-02T01:00:00Z","type":"session_meta","payload":{"id":"\(name)","source":\(source)}}
        """
        try write([metadata] + lines, to: codexPath(name))
    }

    func write(_ lines: [String], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        try touch(url)
    }

    func append(_ line: String, to url: URL, newline: Bool = true) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((line + (newline ? "\n" : "")).utf8))
        try touch(url)
    }

    func touch(_ url: URL) throws {
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: url.path)
        Self.settle()
    }
}
