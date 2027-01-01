import Darwin
import Foundation

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
        exit(1)
    }
}

@main
struct AutomationTests {
    static func main() throws {
        var software = RunningSoftware(apps: ["com.anthropic.claudefordesktop"])
        software.observe(name: "codex", path: "/.codex/packages/app-server-daemon/releases/123/bin/codex")
        software.observe(name: "Claude", path: "/Applications/Claude.app/Contents/MacOS/Claude")
        expect(software.openAgents.isEmpty, "The background Codex daemon and regular Claude chat are not coding sessions")
        software.observe(name: "claude", path: "/usr/local/bin/claude")
        software.observe(name: "codex", path: "/usr/local/bin/codex")
        expect(software.openAgents == ["Claude Code", "Codex"], "Both terminal clients are visible")
        expect(RunningSoftware(apps: ["com.openai.codex"]).openAgents == ["Codex"], "Recognize the desktop app by bundle ID")

        let iso = ISO8601DateFormatter()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let window = AutomationSchedule(days: [2], start: "22:00", end: "06:00")!
        expect(window.contains(iso.date(from: "2026-11-30T22:00:00Z")!, calendar: calendar),
               "the start of Monday's window is included")
        expect(window.contains(iso.date(from: "2026-12-01T05:59:00Z")!, calendar: calendar),
               "Tuesday morning belongs to Monday's overnight window")
        expect(!window.contains(iso.date(from: "2026-12-01T06:00:00Z")!, calendar: calendar),
               "the end of the window is excluded")
        expect(!window.contains(iso.date(from: "2026-12-02T05:59:00Z")!, calendar: calendar),
               "overnight carryover is restricted to selected start days")
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        expect(window.contains(iso.date(from: "2026-12-01T03:00:00Z")!, calendar: calendar),
               "windows use the current local timezone")
        expect(AutomationSchedule(days: [8], start: "22:00", end: "06:00") == nil,
               "out-of-range weekdays are rejected")
        expect(AutomationSchedule(days: [2], start: "25:00", end: "06:00") == nil,
               "out-of-range times are rejected")

        let connectionTable = """
        Active Internet connections (including servers)
        Proto Recv-Q Send-Q  Local Address          Foreign Address        (state)
        tcp4       0      0  *.22                    *.*                    LISTEN
        tcp4       0      0  192.0.2.1.5186          192.0.2.2.22            ESTABLISHED
        tcp6       0      0  fe80::1%en0.5900         fe80::2%en0.52463      ESTABLISHED
        tcp4       0      0  192.0.2.1.22            192.0.2.2.5186          TIME_WAIT
        """
        expect(AutomationProbe.connections(in: connectionTable) == [.screenSharing],
               "listeners, outbound SSH, and expired connections do not hold awake")
        expect(AutomationProbe.connections(in: "error") == nil,
               "an unrecognized connection table is unknown")
        expect(AutomationProbe.connections(in: """
            Active Internet connections (including servers)
            Proto Recv-Q Send-Q  Local Address          Foreign Address        (state)
            tcp4       0      0  192.0.2.1.22            192.0.2.2.5186          ESTABLISHED
            """) == [.ssh], "an established inbound SSH connection is observable")
        expect(AutomationProbe.timeMachineRunning(in: Data()) == nil, "unreadable backup state is unknown")
        let idle = try PropertyListSerialization.data(fromPropertyList: ["Running": false], format: .xml, options: 0)
        let active = try PropertyListSerialization.data(fromPropertyList: ["Running": true], format: .xml, options: 0)
        expect(AutomationProbe.timeMachineRunning(in: idle) == false, "Time Machine's idle flag ends its job")
        expect(AutomationProbe.timeMachineRunning(in: active) == true, "Time Machine's running flag holds a job")

        let ruleJSON = """
        {"version":1,"displayName":"Backups","trigger":{"type":"drive","uuid":"6A1B2020-60CF-4977-877B-054B5CB4FAFC"},"conditions":["onAC"],"actions":["holdUntilJobsFinish"]}
        """
        let rule = try CustomAutomationRule.parse(Data(ruleJSON.utf8))
        expect(rule.displayName == "Backups" && !rule.summary.isEmpty, "a valid rule is previewable")
        let rejected = [
            ruleJSON.replacingOccurrences(of: "holdUntilJobsFinish", with: "exec"),
            ruleJSON.replacingOccurrences(of: "\"version\":1", with: "\"version\":true"),
            ruleJSON.replacingOccurrences(of: "\"version\":1", with: "\"version\":2"),
            ruleJSON.replacingOccurrences(of: "\"version\":1", with: "\"version\":1,\"command\":\"ignored\""),
            ruleJSON.replacingOccurrences(of: "\"onAC\"", with: "\"onAC\",\"onBattery\""),
            ruleJSON.replacingOccurrences(of: "6A1B2020-60CF-4977-877B-054B5CB4FAFC", with: "path")
        ]
        for json in rejected {
            expect((try? CustomAutomationRule.parse(Data(json.utf8))) == nil, "unsupported rule is rejected")
        }

        let suite = "LidAwake.AutomationTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let monitor = AutomationMonitor(defaults: defaults)
        defaults.set(true, forKey: "connectedSSH")
        defaults.set(60, forKey: "connectedGraceSeconds")
        defaults.set("com.example.build", forKey: "armAppBundleID")
        defaults.set(true, forKey: "armAppClosedOnly")
        defaults.set("Home Wi-Fi", forKey: "armWiFiSSID")
        defaults.set("6a1b2020-60cf-4977-877b-054b5cb4fafc", forKey: "armDriveUUID")
        defaults.set(Data(ruleJSON.utf8), forKey: "customAutomationRule")
        defaults.set(true, forKey: "customAutomationEnabled")
        let now = Date(timeIntervalSince1970: 1800000000)
        var signals = AutomationSignals()
        signals.apps = ["com.example.build"]
        signals.wifiSSID = "Home Wi-Fi"
        signals.volumes = ["6A1B2020-60CF-4977-877B-054B5CB4FAFC"]
        signals.connections = [.ssh]
        signals.jobsKnown = false
        let closed = monitor.evaluate(now: now, onAC: true, lidClosed: true, agentsWorking: false, signals: signals)
        expect(closed.holds.count == 5, "independent app, Wi-Fi, drive, connection, and custom holds can coexist")
        expect(!closed.jobsKnown, "unknown job status remains visible to the shared policy")
        signals.connections = nil
        let unreadable = monitor.evaluate(now: now.addingTimeInterval(90), onAC: false, lidClosed: false,
                                          agentsWorking: false, signals: signals)
        expect(unreadable.holds.count == 2 && !unreadable.connectionsKnown,
               "a failed read preserves a connection hold, and the app and Wi-Fi constraints apply")
        signals.connections = []
        let firstDisconnect = monitor.evaluate(now: now.addingTimeInterval(100), onAC: false, lidClosed: false,
                                               agentsWorking: false, signals: signals)
        expect(firstDisconnect.holds.count == 2, "a confirmed disconnect begins the connection grace period")
        let expired = monitor.evaluate(now: now.addingTimeInterval(160), onAC: false, lidClosed: false,
                                       agentsWorking: false, signals: signals)
        expect(expired.holds.count == 1 && !expired.connectionsActive, "a disconnected service releases after grace")
        signals.jobsKnown = true
        let completed = monitor.evaluate(now: now.addingTimeInterval(161), onAC: true, lidClosed: true,
                                         agentsWorking: false, signals: signals)
        expect(completed.holds.count == 3, "confirmed completion releases only the imported rule's hold")

        let jobRule = """
        {"version":1,"displayName":"Jobs","trigger":{"type":"jobsActive"},"actions":["holdAwake"]}
        """
        defaults.set(Data(jobRule.utf8), forKey: "customAutomationRule")
        signals.jobsKnown = false
        func jobRuleHolds() -> Bool {
            monitor.evaluate(now: now, onAC: true, lidClosed: true, agentsWorking: false, signals: signals)
                .holds.contains("Custom rule: Jobs")
        }
        expect(!jobRuleHolds(), "an unreadable job source cannot start a job-activity hold")
        signals.jobsActive = true
        expect(jobRuleHolds(), "confirmed active work starts the job-activity hold")
        signals.jobsActive = false
        expect(jobRuleHolds(), "loss of a known job source preserves the active hold")
        signals.jobsKnown = true
        expect(!jobRuleHolds(), "confirmed idle releases the job-activity hold")

        let temp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temp) }
        let inbox = LocalAutomationInbox(directory: temp.appendingPathComponent("Control"))
        inbox.writeStatus("Armed")
        let path = inbox.directory
        let status = try String(contentsOf: path.appendingPathComponent("status"), encoding: .utf8)
        expect(status.hasSuffix("\nArmed\n"), "status is published to the signed-in user's local inbox")
        expect(try! FileManager.default.attributesOfItem(atPath: path.path)[.posixPermissions] as? Int == 0o700,
               "only the current user can access the command directory")
        let arm = path.appendingPathComponent("1.command")
        try Data("arm\n".utf8).write(to: arm)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: arm.path)
        let pending = path.appendingPathComponent(".pending")
        try Data("disarm\n".utf8).write(to: pending)
        let link = path.appendingPathComponent("2.command")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: pending)
        expect(inbox.consume().map(\.command) == ["arm"], "the inbox consumes committed owner-only files and rejects symlinks")
        expect(inbox.consume().isEmpty, "a consumed command is never applied twice")

        let jobMonitor = AutomationMonitor(defaults: defaults, inbox: inbox)
        let job = Process()
        job.executableURL = URL(fileURLWithPath: "/bin/sleep")
        job.arguments = ["30"]
        try job.run()
        defer {
            if job.isRunning {
                job.terminate()
                job.waitUntilExit()
            }
        }
        let registration = path.appendingPathComponent("3.command")
        try Data("register-job \(job.processIdentifier)\n".utf8).write(to: registration)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: registration.path)
        expect(jobMonitor.readCommands().isEmpty, "registered jobs leave shared arm and disarm untouched")
        let resumedMonitor = AutomationMonitor(defaults: defaults, inbox: inbox)
        let running = resumedMonitor.scan(now: Date(), onAC: false, lidClosed: true, agentsWorking: false)
        expect(running.jobsActive, "a registered finite process holds work across app restarts")
        job.terminate()
        job.waitUntilExit()
        _ = resumedMonitor.scan(now: Date(), onAC: false, lidClosed: true, agentsWorking: false)
        if let recorded = defaults.data(forKey: "automationRegisteredJobs"),
           let jobs = try JSONSerialization.jsonObject(with: recorded) as? [Any] {
            expect(jobs.isEmpty, "confirmed process termination clears a persisted job")
        } else {
            expect(false, "registration was persisted before the job ended")
        }

        let download = Process()
        let payload = temp.appendingPathComponent("download-payload")
        expect(mkfifo(payload.path, 0o600) == 0, "could not create a local download fixture")
        let writer = open(payload.path, O_RDWR | O_NONBLOCK | O_CLOEXEC)
        expect(writer >= 0, "could not hold the download fixture open")
        defer { close(writer) }
        download.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        download.arguments = ["--silent", "--output", "/dev/null", payload.absoluteString]
        try download.run()
        defer {
            if download.isRunning {
                download.terminate()
                download.waitUntilExit()
            }
        }
        _ = resumedMonitor.scan(now: Date(), onAC: false, lidClosed: true, agentsWorking: false)
        let tracked = try defaults.data(forKey: "automationDownloadJobs").map {
            try JSONSerialization.jsonObject(with: $0) as? [[String: Any]]
        } ?? nil
        download.terminate()
        download.waitUntilExit()
        expect(tracked?.contains { $0["pid"] as? Int32 == download.processIdentifier } == true,
               "a real ongoing curl transfer is detected without registration")

        // Nobody asks, so no helper program is started. What is not known must never pass for finished.
        for key in ["connectedSSH", "connectedScreenSharing", "customAutomationEnabled", "armWiFiSSID", "armDriveUUID"] { defaults.removeObject(forKey: key) }
        defaults.removeObject(forKey: "automationDownloadJobs")
        let quiet = AutomationMonitor(defaults: defaults, inbox: inbox), nothing = AutomationNeeds(connections: false, backup: false)
        var ssh = AutomationSignals()
        ssh.connections = [.ssh]
        expect(quiet.evaluate(now: Date(), onAC: true, lidClosed: true, agentsWorking: false, signals: ssh).connectionsActive,
               "a connection is seen while somebody asks")
        let unasked = quiet.scan(now: Date(), onAC: true, lidClosed: true, agentsWorking: false, needs: nothing)
        expect(!unasked.connectionsKnown && !unasked.connectionsActive && !unasked.jobsKnown && !unasked.jobsActive && unasked.notices.isEmpty,
               "without a question there is no answer, and no complaint about it")
        var none = AutomationSignals()
        none.connections = []
        expect(!quiet.evaluate(now: Date(), onAC: true, lidClosed: true, agentsWorking: false, signals: none).connectionsActive,
               "an old connection doesn't count once somebody asks again")
        let asked = quiet.scan(now: Date(), onAC: true, lidClosed: true, agentsWorking: false)
        // Whatever macOS lets its own programs tell on this Mac.
        let hasTable = AutomationProbe.run("/usr/sbin/netstat", ["-an", "-p", "tcp"])
            .flatMap { AutomationProbe.connections(in: String(decoding: $0, as: UTF8.self)) } != nil
        expect(asked.connectionsKnown == hasTable && asked.jobsKnown, "both are asked for as soon as a session needs them")
        defaults.set(true, forKey: "connectedSSH")
        expect(quiet.scan(now: Date(), onAC: true, lidClosed: true, agentsWorking: false, needs: nothing).connectionsKnown == hasTable,
               "a setting that needs connections always gets them")
        defaults.removeObject(forKey: "connectedSSH")

        // Remembering processes gives the same answer as asking for all of them.
        let table = RunningSoftware.ProcessTable()
        for _ in 0..<3 {
            let kept = RunningSoftware.read(table), fresh = RunningSoftware.read()
            expect(kept.openAgents == fresh.openAgents && kept.apps == fresh.apps && !kept.apps.isEmpty, "the same apps and agents are open")
        }
        let late = Process()
        late.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        late.arguments = download.arguments
        try late.run()
        _ = quiet.scan(now: Date(), onAC: true, lidClosed: true, agentsWorking: false, software: .read(table), needs: nothing)
        expect(quiet.scan(now: Date(), onAC: true, lidClosed: true, agentsWorking: false, software: .read(table), needs: nothing).jobsActive,
               "a download that starts later is active work at once")
        late.terminate()
        late.waitUntilExit()

        print("Automation tests passed")
    }
}
