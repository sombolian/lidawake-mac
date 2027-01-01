import AppKit
import CoreFoundation
import CoreLocation
import CoreWLAN
import Darwin
import Foundation

struct AutomationSnapshot {
    var holds: Set<String> = []
    var jobsActive = false
    var jobsKnown = true
    var connectionsActive = false
    var connectionsKnown = true
    var notices: [String] = []
}

struct AutomationSchedule {
    let days: Set<Int>
    let start: String
    let end: String
    private let startMinute: Int
    private let endMinute: Int

    init?(days: [Int], start: String, end: String) {
        guard !days.isEmpty, days.allSatisfy({ (1...7).contains($0) }),
              let startMinute = Self.minute(of: start), let endMinute = Self.minute(of: end),
              startMinute != endMinute else { return nil }
        self.days = Set(days)
        self.start = start
        self.end = end
        self.startMinute = startMinute
        self.endMinute = endMinute
    }

    func contains(_ date: Date, calendar: Calendar = .autoupdatingCurrent) -> Bool {
        let components = calendar.dateComponents([.weekday, .hour, .minute], from: date)
        guard let weekday = components.weekday, let hour = components.hour, let minute = components.minute else {
            return false
        }
        let time = hour * 60 + minute
        if startMinute < endMinute {
            return days.contains(weekday) && (startMinute..<endMinute).contains(time)
        }
        if time >= startMinute {
            return days.contains(weekday)
        }
        let yesterday = weekday == 1 ? 7 : weekday - 1
        return time < endMinute && days.contains(yesterday)
    }

    private static func minute(of time: String) -> Int? {
        guard time.utf8.count == 5 else { return nil }
        let digits = Array(time.utf8)
        guard digits[2] == 58,
              [digits[0], digits[1], digits[3], digits[4]].allSatisfy({ (48...57).contains($0) }),
              let hour = Int(time.prefix(2)), let minute = Int(time.suffix(2)),
              (0..<24).contains(hour), (0..<60).contains(minute) else { return nil }
        return hour * 60 + minute
    }
}

/// Answers that cost a helper program each. Nobody starts one for an answer that changes nothing.
struct AutomationNeeds {
    var connections = true
    var backup = true
}

enum RemoteService: String, CaseIterable {
    case ssh, screenSharing

    var port: Int {
        switch self {
        case .ssh: return 22
        case .screenSharing: return 5900
        }
    }

    var title: String {
        switch self {
        case .ssh: return "SSH"
        case .screenSharing: return "Screen Sharing"
        }
    }
}

struct AutomationVolume {
    let name: String
    let uuid: String
}

struct AutomationSignals {
    var apps: Set<String> = []
    var wifiSSID: String?
    var volumes: Set<String> = []
    var connections: Set<RemoteService>?
    var jobsActive = false
    var jobsKnown = true
}

struct CustomAutomationRule {
    enum Trigger {
        case app(String, closedOnly: Bool)
        case wifi(String, acOnly: Bool)
        case schedule(AutomationSchedule)
        case drive(UUID)
        case connection(RemoteService)
        case agentsWorking
        case jobsActive
        case acPower
        case lidClosed
    }

    enum Condition: String, CaseIterable {
        case onAC, onBattery, lidClosed, lidOpen

        var description: String {
            switch self {
            case .onAC: return "on AC power"
            case .onBattery: return "on battery"
            case .lidClosed: return "with the lid closed"
            case .lidOpen: return "with the lid open"
            }
        }

        func matches(onAC: Bool, lidClosed: Bool) -> Bool {
            switch self {
            case .onAC: return onAC
            case .onBattery: return !onAC
            case .lidClosed: return lidClosed
            case .lidOpen: return !lidClosed
            }
        }
    }

    enum Action: String {
        case holdAwake, holdUntilJobsFinish
    }

    enum ValidationError: LocalizedError {
        case invalid(String)

        var errorDescription: String? {
            switch self {
            case .invalid(let message): return message
            }
        }
    }

    let displayName: String
    let trigger: Trigger
    let conditions: [Condition]
    let action: Action

    var summary: String {
        let description: String
        switch trigger {
        case .app(let id, let closedOnly): description = "\(id) is running" + (closedOnly ? " with the lid closed" : "")
        case .wifi(let name, let acOnly): description = "connected to \(name)" + (acOnly ? " on AC power" : "")
        case .schedule(let window):
            let names = Calendar.autoupdatingCurrent.shortWeekdaySymbols
            let days = window.days.sorted().map { names[$0 - 1] }.joined(separator: ", ")
            description = "\(window.start)–\(window.end) local time on \(days)"
        case .drive(let uuid): description = "volume \(uuid.uuidString) is mounted"
        case .connection(let service): description = "an inbound \(service.title) connection is active"
        case .agentsWorking: description = "a tracked agent is working"
        case .jobsActive: description = "a tracked job is active"
        case .acPower: description = "on AC power"
        case .lidClosed: description = "the lid is closed"
        }
        let requirements = ([description] + conditions.map(\.description)).joined(separator: " and ")
        let actionText = action == .holdAwake ? "Keep awake" : "Keep awake while waiting for tracked jobs"
        return "\(actionText) when \(requirements)."
    }

    static func parse(_ data: Data) throws -> Self {
        guard data.count <= 16_384 else { throw ValidationError.invalid("The rule exceeds 16 KB.") }
        guard let rule = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(rule.keys).isSubset(of: ["version", "displayName", "trigger", "conditions", "actions"]),
              let version = rule["version"] as? NSNumber,
              CFGetTypeID(version) != CFBooleanGetTypeID(), version == 1 else {
            throw ValidationError.invalid("Use the LidAwake version 1 rule format.")
        }
        guard let name = cleanString(rule["displayName"], limit: 80) else {
            throw ValidationError.invalid("Enter a display name of up to 80 characters.")
        }
        guard let fields = rule["trigger"] as? [String: Any], let trigger = parseTrigger(fields) else {
            throw ValidationError.invalid("Choose a supported trigger with valid parameters.")
        }
        let rawConditions = rule["conditions"] ?? [String]()
        guard let names = rawConditions as? [String], Set(names).count == names.count else {
            throw ValidationError.invalid("Each condition must be unique.")
        }
        let conditions = names.compactMap(Condition.init(rawValue:))
        let conditionSet = Set(conditions)
        guard conditions.count == names.count,
              !conditionSet.isSuperset(of: [.onAC, .onBattery]),
              !conditionSet.isSuperset(of: [.lidOpen, .lidClosed]) else {
            throw ValidationError.invalid("Choose supported conditions that can apply together.")
        }
        switch trigger {
        case .app(_, closedOnly: true), .lidClosed:
            guard !conditionSet.contains(.lidOpen) else {
                throw ValidationError.invalid("The trigger requires a closed lid.")
            }
        case .wifi(_, acOnly: true), .acPower:
            guard !conditionSet.contains(.onBattery) else {
                throw ValidationError.invalid("The trigger requires AC power.")
            }
        default: break
        }
        guard let actions = rule["actions"] as? [String], actions.count == 1,
              let action = Action(rawValue: actions[0]) else {
            throw ValidationError.invalid("Choose one supported awake action.")
        }
        return Self(displayName: name, trigger: trigger, conditions: conditions, action: action)
    }

    private static func parseTrigger(_ fields: [String: Any]) -> Trigger? {
        guard let type = fields["type"] as? String else { return nil }
        let keys = Set(fields.keys)
        switch type {
        case "app":
            guard keys.isSubset(of: ["type", "bundleID", "closedOnly"]),
                  let id = cleanString(fields["bundleID"], limit: 255),
                  id.range(of: "^[A-Za-z0-9-]+(?:\\.[A-Za-z0-9-]+)+$", options: .regularExpression) != nil,
                  let closedOnly = bool(fields["closedOnly"] ?? false) else { return nil }
            return .app(id, closedOnly: closedOnly)
        case "wifi":
            guard keys.isSubset(of: ["type", "ssid", "acOnly"]),
                  let ssid = fields["ssid"] as? String, (1...32).contains(ssid.utf8.count),
                  ssid.rangeOfCharacter(from: .controlCharacters) == nil,
                  let acOnly = bool(fields["acOnly"] ?? true) else { return nil }
            return .wifi(ssid, acOnly: acOnly)
        case "schedule":
            guard keys == ["type", "days", "start", "end"],
                  let dayValues = fields["days"] as? [NSNumber],
                  dayValues.allSatisfy({
                      CFGetTypeID($0) != CFBooleanGetTypeID() && $0.doubleValue == Double($0.intValue)
                  }),
                  let start = fields["start"] as? String, let end = fields["end"] as? String,
                  let window = AutomationSchedule(days: dayValues.map(\.intValue), start: start, end: end) else {
                return nil
            }
            return .schedule(window)
        case "drive":
            guard keys == ["type", "uuid"], let value = fields["uuid"] as? String,
                  let uuid = UUID(uuidString: value) else { return nil }
            return .drive(uuid)
        case "connection":
            guard keys == ["type", "service"], let value = fields["service"] as? String,
                  let service = RemoteService(rawValue: value) else { return nil }
            return .connection(service)
        case "agentsWorking": return keys == ["type"] ? .agentsWorking : nil
        case "jobsActive": return keys == ["type"] ? .jobsActive : nil
        case "acPower": return keys == ["type"] ? .acPower : nil
        case "lidClosed": return keys == ["type"] ? .lidClosed : nil
        default: return nil
        }
    }

    private static func cleanString(_ input: Any?, limit: Int) -> String? {
        guard let string = input as? String, string.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed.count <= limit ? trimmed : nil
    }

    private static func bool(_ value: Any) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }
}

enum AutomationProbe {
    static func connections(in table: String) -> Set<RemoteService>? {
        var hasHeader = false
        var services: Set<RemoteService> = []
        for line in table.split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: \.isWhitespace)
            if fields.count >= 8, fields[0] == "Proto", fields[3] == "Local", fields[5] == "Foreign" {
                hasHeader = true
            }
            guard fields.first?.hasPrefix("tcp") == true else { continue }
            guard fields.count >= 6 else { return nil }
            guard fields[5] == "ESTABLISHED",
                  let port = fields[3].split(separator: ".").last.flatMap({ Int($0) }),
                  let service = RemoteService.allCases.first(where: { $0.port == port }) else { continue }
            services.insert(service)
        }
        return hasHeader ? services : nil
    }

    static func timeMachineRunning(in data: Data) -> Bool? {
        guard let value = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let fields = value as? [String: Any], let running = fields["Running"] as? NSNumber else { return nil }
        if running == 0 { return false }
        if running == 1 { return true }
        return nil
    }

    static func run(_ executable: String, _ arguments: [String]) -> Data? {
        guard let file = tmpfile() else { return nil }
        defer { fclose(file) }
        let output = FileHandle(fileDescriptor: fileno(file), closeOnDealloc: false)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do {
            try process.run()
            if exited.wait(timeout: .now() + 2) == .timedOut {
                process.terminate()
                return nil
            }
            guard process.terminationStatus == 0 else { return nil }
            try output.seek(toOffset: 0)
            let limit = 4 * 1024 * 1024
            guard let data = try output.read(upToCount: limit), data.count < limit else { return nil }
            return data
        } catch {
            return nil
        }
    }
}

private struct JobProcess: Codable, Hashable {
    let pid: pid_t
    let started: UInt64
    let microseconds: UInt64

    var startTime: Date {
        Date(timeIntervalSince1970: Double(started) + Double(microseconds) / 1_000_000)
    }

    static func read(_ pid: pid_t) -> (identity: Self, name: String, running: Bool)? {
        var info = proc_bsdinfo()
        let size = MemoryLayout<proc_bsdinfo>.size
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(size)) == size,
              info.pbi_uid == geteuid() else { return nil }
        let name = withUnsafeBytes(of: &info.pbi_name) { bytes in
            String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        return (Self(pid: pid, started: info.pbi_start_tvsec, microseconds: info.pbi_start_tvusec),
                name, info.pbi_status != SZOMB)
    }

    var isRunning: Bool? {
        if let current = Self.read(pid) { return current.identity == self && current.running }
        return kill(pid, 0) == -1 && errno == ESRCH ? false : nil
    }
}

// Reuse the existing download scan for CLI presence. Only inspect executable
// names and paths, never command arguments or the contents of a running task.
struct RunningSoftware {
    let apps: Set<String>
    private(set) var openAgents: Set<String> = []
    fileprivate var downloads: Set<JobProcess>?

    init(apps: Set<String>) {
        self.apps = apps
        if apps.contains("com.openai.codex") { openAgents.insert("Codex") }
    }

    mutating func observe(name: String, path: @autoclosure () -> String) {
        switch name {
        case "codex" where !path().contains("/app-server-daemon/"): openAgents.insert("Codex")
        case "claude", "claude-code": openAgents.insert("Claude Code")
        default: break
        }
    }

    private static func executable(_ pid: pid_t) -> String {
        var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return String(decoding: buffer.prefix(max(0, Int(length))), as: UTF8.self)
    }

    static func read(_ table: ProcessTable = ProcessTable()) -> Self {
        var result = Self(apps: table.apps())
        result.downloads = result.scanProcesses(table)
        return result
    }

    /// What is known of each process. A name only changes when a young process turns into
    /// another program, so older ones are asked again now and then, and not each time.
    final class ProcessTable {
        fileprivate struct Entry {
            let process: (identity: JobProcess, name: String, running: Bool)?
            let path: String
            let readAt: TimeInterval
        }

        fileprivate var entries: [pid_t: Entry] = [:]
        private let lock = NSLock()
        private var known: (apps: Set<String>, at: TimeInterval)?
        private var observation: NSKeyValueObservation?

        /// Apps come and go seldom, and macOS says when.
        fileprivate func apps() -> Set<String> {
            let now = ProcessInfo.processInfo.systemUptime
            if observation == nil {
                observation = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
                    guard let self else { return }
                    self.lock.withLock { self.known = nil }
                }
            }
            if let known = lock.withLock({ known }), now - known.at < Self.interval { return known.apps }
            // Before the question: a change during it makes the answer old at once.
            lock.withLock { known = ([], now) }
            let apps = Set(NSWorkspace.shared.runningApplications.compactMap { $0.isTerminated ? nil : $0.bundleIdentifier })
            lock.withLock { if known != nil { known = (apps, now) } }
            return apps
        }

        private static let young: TimeInterval = 20, interval: TimeInterval = 30
        /// Something follows from these, so they are always looked at.
        private static let counted: Set<String> = ["codex", "claude", "claude-code", "curl", "wget", "wget2"]

        fileprivate func entry(_ pid: pid_t, now: TimeInterval) -> Entry {
            if let known = entries[pid], let process = known.process, process.running, !Self.counted.contains(process.name),
               known.readAt - Self.uptime(of: process.identity, now: now) > Self.young, now - known.readAt < Self.interval { return known }
            let process = JobProcess.read(pid)
            // Only this one name needs the path as well.
            let entry = Entry(process: process, path: process?.name == "codex" ? RunningSoftware.executable(pid) : "", readAt: now)
            entries[pid] = entry
            return entry
        }

        private static func uptime(of identity: JobProcess, now: TimeInterval) -> TimeInterval {
            now - Date().timeIntervalSince(identity.startTime)
        }

        fileprivate func keep(_ pids: Set<pid_t>) { entries = entries.filter { pids.contains($0.key) } }
    }

    private mutating func scanProcesses(_ table: ProcessTable) -> Set<JobProcess>? {
        let size = proc_listpids(UInt32(PROC_UID_ONLY), geteuid(), nil, 0)
        guard size > 0 else { return nil }
        let stride = MemoryLayout<pid_t>.stride
        let capacity = Int(size) / stride + 64
        var pids = [pid_t](repeating: 0, count: capacity)
        let count = pids.withUnsafeMutableBytes {
            proc_listpids(UInt32(PROC_UID_ONLY), geteuid(), $0.baseAddress, Int32($0.count))
        }
        guard count > 0, Int(count) < capacity * stride else { return nil }
        let names = Set(["curl", "wget", "wget2"])
        var found = Set<JobProcess>()
        let now = ProcessInfo.processInfo.systemUptime, current = pids.prefix(Int(count) / stride).filter { $0 > 0 }
        for pid in current {
            let entry = table.entry(pid, now: now)
            guard let process = entry.process, process.running else { continue }
            observe(name: process.name, path: entry.path)
            if names.contains(process.name) { found.insert(process.identity) }
        }
        table.keep(Set(current))
        return found
    }
}

final class AutomationMonitor {
    private let defaults: UserDefaults
    private let inbox: LocalAutomationInbox
    private var disconnectedSince: [RemoteService: Date] = [:]
    private var connected: Set<RemoteService> = []
    private var registeredJobs: Set<JobProcess>
    private var downloadJobs: Set<JobProcess>
    private var hasUnfinishedObservedJobs: Bool

    init(defaults: UserDefaults, inbox: LocalAutomationInbox = LocalAutomationInbox()) {
        self.defaults = defaults
        self.inbox = inbox
        registeredJobs = Self.savedJobs("automationRegisteredJobs", defaults)
        downloadJobs = Self.savedJobs("automationDownloadJobs", defaults)
        hasUnfinishedObservedJobs = defaults.bool(forKey: "automationHadObservedJobs")
    }

    @MainActor
    static func requestWiFiAccess() {
        WiFiPermission.shared.request()
    }

    static func mountedVolumes() -> [AutomationVolume] {
        let keys: [URLResourceKey] = [.volumeUUIDStringKey, .volumeNameKey]
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: []) ?? []
        return volumes.compactMap { url in
            guard let attributes = try? url.resourceValues(forKeys: Set(keys)),
                  let value = attributes.volumeUUIDString, let uuid = UUID(uuidString: value) else { return nil }
            return AutomationVolume(name: attributes.volumeName ?? url.lastPathComponent, uuid: uuid.uuidString)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// - needs: what the current session asks for. What the settings ask for is added here.
    func scan(now: Date, onAC: Bool, lidClosed: Bool, agentsWorking: Bool,
              software: RunningSoftware = .read(), needs: AutomationNeeds = AutomationNeeds()) -> AutomationSnapshot {
        let rule = importedRule
        let needsConnections = needs.connections || defaults.bool(forKey: "connectedSSH")
            || defaults.bool(forKey: "connectedScreenSharing") || rule?.needsConnection == true
        var signals = AutomationSignals()
        signals.apps = software.apps
        if defaults.string(forKey: "armWiFiSSID")?.isEmpty == false || rule?.needsWiFi == true {
            signals.wifiSSID = CWWiFiClient.shared().interface()?.ssid()
        }
        if defaults.string(forKey: "armDriveUUID")?.isEmpty == false || rule?.needsVolume == true {
            signals.volumes = Set(Self.mountedVolumes().map(\.uuid))
        }
        if needsConnections {
            signals.connections = AutomationProbe.run("/usr/sbin/netstat", ["-an", "-p", "tcp"])
                .flatMap { String(data: $0, encoding: .utf8) }
                .flatMap(AutomationProbe.connections)
        } else {
            // Whatever was connected when somebody last asked is no evidence later.
            (connected, disconnectedSince) = ([], [:])
        }
        (signals.jobsActive, signals.jobsKnown) = observeJobs(discovered: software.downloads,
                                                              asksForBackup: needs.backup || rule?.needsJobs == true)
        return evaluate(now: now, onAC: onAC, lidClosed: lidClosed, agentsWorking: agentsWorking, signals: signals)
    }

    func evaluate(now: Date, onAC: Bool, lidClosed: Bool, agentsWorking: Bool,
                  signals: AutomationSignals) -> AutomationSnapshot {
        let rule = importedRule
        if (signals.jobsKnown || signals.jobsActive) && hasUnfinishedObservedJobs != signals.jobsActive {
            hasUnfinishedObservedJobs = signals.jobsActive
            defaults.set(signals.jobsActive, forKey: "automationHadObservedJobs")
        }
        let grace = (defaults.object(forKey: "connectedGraceSeconds") as? NSNumber)?.doubleValue ?? 60
        let connectionHolds = updateConnections(signals.connections, now: now, grace: min(max(grace, 0), 3_600))
        var snapshot = AutomationSnapshot(jobsActive: signals.jobsActive, jobsKnown: signals.jobsKnown,
                                          connectionsActive: !connectionHolds.isEmpty,
                                          connectionsKnown: signals.connections != nil)
        if defaults.bool(forKey: "connectedSSH"), connectionHolds.contains(.ssh) {
            snapshot.holds.insert("Inbound SSH connection")
        }
        if defaults.bool(forKey: "connectedScreenSharing"), connectionHolds.contains(.screenSharing) {
            snapshot.holds.insert("Inbound Screen Sharing connection")
        }
        if !snapshot.connectionsKnown &&
            (defaults.bool(forKey: "connectedSSH") || defaults.bool(forKey: "connectedScreenSharing") ||
             rule?.needsConnection == true) {
            snapshot.notices.append("Inbound connection status is unavailable.")
        }
        if let id = defaults.string(forKey: "armAppBundleID"), signals.apps.contains(id),
           !defaults.bool(forKey: "armAppClosedOnly") || lidClosed {
            snapshot.holds.insert("App running: \(id)")
        }
        if let ssid = defaults.string(forKey: "armWiFiSSID"), !ssid.isEmpty,
           !(defaults.object(forKey: "armWiFiACOnly") as? Bool ?? true) || onAC,
           ssid == signals.wifiSSID {
            snapshot.holds.insert("Wi-Fi network: \(ssid)")
        }
        if defaults.bool(forKey: "armScheduleEnabled"),
           let start = defaults.string(forKey: "armScheduleStart"),
           let end = defaults.string(forKey: "armScheduleEnd"),
           let schedule = AutomationSchedule(days: defaults.array(forKey: "armScheduleDays") as? [Int] ?? Array(1...7),
                                             start: start, end: end),
           schedule.contains(now) {
            snapshot.holds.insert("Scheduled window")
        }
        if let id = defaults.string(forKey: "armDriveUUID"), let uuid = UUID(uuidString: id),
           signals.volumes.contains(uuid.uuidString) {
            snapshot.holds.insert("Connected drive")
        }
        if let rule, rule.matches(now: now, onAC: onAC, lidClosed: lidClosed, agentsWorking: agentsWorking,
                                  signals: signals, connections: connectionHolds,
                                  hasUnfinishedObservedJobs: hasUnfinishedObservedJobs) {
            snapshot.holds.insert("Custom rule: \(rule.displayName)")
        }
        if signals.wifiSSID == nil && (rule?.needsWiFi == true || defaults.string(forKey: "armWiFiSSID")?.isEmpty == false) {
            snapshot.notices.append("Wi-Fi network name unavailable. Check the connection and Location Services.")
        }
        return snapshot
    }

    func readCommands() -> [String] {
        var commands: [String] = []
        let previousJobs = registeredJobs
        for (command, receivedAt) in inbox.consume() {
            if command == "arm" || command == "disarm" {
                commands.append(command)
            } else if command.hasPrefix("register-job "),
                      let pid = pid_t(command.dropFirst("register-job ".count)), pid > 1,
                      let process = JobProcess.read(pid), process.running,
                      process.identity.startTime <= receivedAt {
                registeredJobs.insert(process.identity)
            }
        }
        saveJobs(registeredJobs, previous: previousJobs, key: "automationRegisteredJobs")
        return commands
    }

    func writeStatus(_ status: String) {
        inbox.writeStatus(status)
    }

    private var importedRule: CustomAutomationRule? {
        guard defaults.bool(forKey: "customAutomationEnabled"),
              let data = defaults.data(forKey: "customAutomationRule") else { return nil }
        return try? CustomAutomationRule.parse(data)
    }

    private func updateConnections(_ services: Set<RemoteService>?, now: Date, grace: TimeInterval) -> Set<RemoteService> {
        if let services {
            for service in RemoteService.allCases {
                if services.contains(service) {
                    disconnectedSince.removeValue(forKey: service)
                } else if connected.contains(service) {
                    disconnectedSince[service] = now
                }
            }
            connected = services
            disconnectedSince = disconnectedSince.filter { now.timeIntervalSince($0.value) < grace }
        }
        return connected.union(disconnectedSince.keys)
    }

    /// Without asking for a backup, quiet jobs are unknown and never complete.
    private func observeJobs(discovered: Set<JobProcess>?, asksForBackup: Bool) -> (active: Bool, known: Bool) {
        let beforeRegistration = registeredJobs
        let beforeDownload = downloadJobs
        let backup = asksForBackup
            ? AutomationProbe.run("/usr/bin/tmutil", ["status", "-X"]).flatMap(AutomationProbe.timeMachineRunning) : nil
        downloadJobs.formUnion(discovered ?? [])
        let processes = registeredJobs.union(downloadJobs)
        var known = backup != nil && discovered != nil
        var active = backup == true
        for process in processes {
            switch process.isRunning {
            case true?: active = true
            case false?:
                registeredJobs.remove(process)
                downloadJobs.remove(process)
            case nil: known = false
            }
        }
        saveJobs(registeredJobs, previous: beforeRegistration, key: "automationRegisteredJobs")
        saveJobs(downloadJobs, previous: beforeDownload, key: "automationDownloadJobs")
        return (active, known)
    }

    private func saveJobs(_ jobs: Set<JobProcess>, previous: Set<JobProcess>, key: String) {
        guard jobs != previous, let data = try? JSONEncoder().encode(jobs) else { return }
        defaults.set(data, forKey: key)
    }

    private static func savedJobs(_ key: String, _ defaults: UserDefaults) -> Set<JobProcess> {
        guard let data = defaults.data(forKey: key),
              let jobs = try? JSONDecoder().decode(Set<JobProcess>.self, from: data) else { return [] }
        return Set(jobs.filter { $0.pid > 1 })
    }
}

@MainActor
private final class WiFiPermission {
    static let shared = WiFiPermission()
    private let manager = CLLocationManager()

    func request() {
        guard manager.authorizationStatus == .notDetermined else { return }
        manager.requestWhenInUseAuthorization()
    }
}

extension CustomAutomationRule {
    var needsWiFi: Bool {
        if case .wifi = trigger { return true }
        return false
    }

    fileprivate var needsVolume: Bool {
        if case .drive = trigger { return true }
        return false
    }

    fileprivate var needsJobs: Bool {
        if case .jobsActive = trigger { return true }
        return action == .holdUntilJobsFinish
    }

    fileprivate var needsConnection: Bool {
        if case .connection = trigger { return true }
        return false
    }

    fileprivate func matches(now: Date, onAC: Bool, lidClosed: Bool, agentsWorking: Bool, signals: AutomationSignals,
                             connections: Set<RemoteService>, hasUnfinishedObservedJobs: Bool) -> Bool {
        guard conditions.allSatisfy({ $0.matches(onAC: onAC, lidClosed: lidClosed) }),
              action == .holdAwake || signals.jobsActive || !signals.jobsKnown else { return false }
        switch trigger {
        case .app(let id, let closedOnly): return (!closedOnly || lidClosed) && signals.apps.contains(id)
        case .wifi(let ssid, let acOnly): return (!acOnly || onAC) && signals.wifiSSID == ssid
        case .schedule(let schedule): return schedule.contains(now)
        case .drive(let uuid): return signals.volumes.contains(uuid.uuidString)
        case .connection(let service): return connections.contains(service)
        case .agentsWorking: return agentsWorking
        case .jobsActive: return hasUnfinishedObservedJobs
        case .acPower: return onAC
        case .lidClosed: return lidClosed
        }
    }
}

struct LocalAutomationInbox {
    let directory: URL

    init(directory: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/LidAwake-Control", isDirectory: true)) {
        self.directory = directory
    }

    func writeStatus(_ status: String) {
        guard prepare() else { return }
        let file = directory.appendingPathComponent(".status-\(UUID().uuidString)")
        let destination = directory.appendingPathComponent("status")
        let header = "\(getpid())\n\(Int(Date().timeIntervalSince1970))\n"
        defer { try? FileManager.default.removeItem(at: file) }
        do {
            try Data((header + status + "\n").utf8).write(to: file, options: .withoutOverwriting)
            guard chmod(file.path, 0o600) == 0 else { return }
            _ = rename(file.path, destination.path)
        } catch {
            return
        }
    }

    func consume() -> [(command: String, receivedAt: Date)] {
        guard prepare(), let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
        return files.filter { $0.pathExtension == "command" }.compactMap { file in
            defer { _ = unlink(file.path) }
            return command(at: file)
        }.sorted { $0.receivedAt < $1.receivedAt }
    }

    private func prepare() -> Bool {
        _ = mkdir(directory.path, 0o700)
        var info = stat()
        return lstat(directory.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR &&
            info.st_uid == geteuid() && info.st_mode & 0o777 == 0o700
    }

    private func command(at file: URL) -> (command: String, receivedAt: Date)? {
        let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_mode & 0o777 == 0o600, info.st_nlink == 1,
              (1...128).contains(info.st_size) else { return nil }
        let receivedAt = Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec) +
            Double(info.st_mtimespec.tv_nsec) / 1_000_000_000)
        guard abs(receivedAt.timeIntervalSinceNow) <= 120,
              let data = try? handle.read(upToCount: 128),
              let text = String(data: data, encoding: .utf8) else { return nil }
        return (text.trimmingCharacters(in: .newlines), receivedAt)
    }
}
