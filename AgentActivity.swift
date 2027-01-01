import Foundation

enum AgentRunState: Equatable, Codable {
    case running
    case waiting
    case finished
    case failed
    case rateLimited(reset: Date?)
    case unknown
}

struct AgentRun: Codable, Equatable {
    let id: String
    let provider: String
    let state: AgentRunState
    let updatedAt: Date
    let sessionID: String?

    init(id: String, provider: String, state: AgentRunState, updatedAt: Date, sessionID: String? = nil) {
        self.id = id
        self.provider = provider
        self.state = state
        self.updatedAt = updatedAt
        self.sessionID = sessionID
    }
}

struct AgentProviderStatus: Equatable, Identifiable {
    let name: String
    let isRunning: Bool
    var id: String { name }
    var label: String { isRunning ? "Running" : "Not running" }
}

// One source for the panel, the command line, and automatic wake decisions.
// A log file alone does not mean its application is still open.
struct AgentActivity {
    let providers: [AgentProviderStatus]
    var isRunning: Bool { providers.contains(where: \.isRunning) }

    init(runs: [AgentRun], openProviders: Set<String>) {
        let running = Set(runs.lazy.filter { $0.state == .running }.map(\.provider))
        providers = openProviders.map { AgentProviderStatus(name: $0, isRunning: running.contains($0)) }
            .sorted {
                if $0.isRunning != $1.isRunning { return $0.isRunning }
                return $0.name < $1.name
            }
    }
}

struct AgentSnapshot {
    let runs: [AgentRun]
    let reliable: Bool
}

// One owner calls scan serially on a utility queue.
final class AgentActivityMonitor {
    private enum Provider: String {
        case claude = "Claude Code"
        case codex = "Codex"
    }

    private struct Cursor {
        let identity: JournalIndex.Identity
        let owner: String
        var modified: Date
        var anchor: Int?
        var offset: UInt64 = 0
        var discardUntilNewline = false
        var gap = false
        var sawActivity = false
        var startedMidFile = false
        var activeTurn: String?
        var quotaReset: (turn: String, time: Date)?
    }

    private struct Checkpoint: Codable, Equatable {
        var runs: [String: AgentRun] = [:]
        var codexChildren: [String: AgentRun] = [:]
        var pendingInputs: [String: Set<String>] = [:]
    }

    private let fileManager = FileManager.default
    private let claudeJournals: JournalIndex
    private let codexJournals: JournalIndex
    private let checkpoint: URL?
    private let checkpointInterval: TimeInterval
    private var checkpointAt = Date.distantPast
    private var lastSaveWorked = true
    private let isoDate: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
    private let fractionalISODate: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private var activity = Checkpoint()
    private var saved = Checkpoint()
    private var checkpointUnreadable = false
    private var cursors: [URL: Cursor] = [:]
    private var scanTime = Date.distantPast
    private var resumableCodexIDs = Set<String>()
    // The last answer, for as long as neither a journal nor the time can change it.
    private var answer: AgentSnapshot?
    private var answerFrom = Date.distantPast
    private var answerEnds = Date.distantPast
    private var visible = Set<URL>()
    private var hasChanged = true

    private let initialHistory: TimeInterval = 86_400
    private let terminalHistory: TimeInterval = 3_600
    private let quietInterval: TimeInterval = 1_800
    private let bootstrapBytes: UInt64 = 1_048_576
    private let readBudget: UInt64 = 8_388_608
    private let maximumLineBytes = 1_048_576

    convenience init() {
        let environment = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser
        func providerHome(_ variable: String, _ fallback: String) -> URL {
            if let path = environment[variable], path.hasPrefix("/") {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
            return home.appendingPathComponent(fallback, isDirectory: true)
        }
        let support = home.appendingPathComponent("Library/Application Support/LidAwake", isDirectory: true)
        self.init(
            claudeProjects: providerHome("CLAUDE_CONFIG_DIR", ".claude").appendingPathComponent("projects", isDirectory: true),
            codexSessions: providerHome("CODEX_HOME", ".codex").appendingPathComponent("sessions", isDirectory: true),
            checkpoint: support.appendingPathComponent("agent-activity.json"),
            watches: true, checkpointInterval: 30
        )
    }

    /// - checkpointInterval: the journals can be read again, so losing the last seconds costs nothing.
    init(claudeProjects: URL, codexSessions: URL, checkpoint: URL? = nil, watches: Bool = false, checkpointInterval: TimeInterval = 0) {
        claudeJournals = JournalIndex(root: claudeProjects, watches: watches)
        codexJournals = JournalIndex(root: codexSessions, watches: watches)
        self.checkpoint = checkpoint
        self.checkpointInterval = checkpointInterval
        if let checkpoint {
            do {
                let data = try Data(contentsOf: checkpoint)
                activity = try JSONDecoder().decode(Checkpoint.self, from: data)
                saved = activity
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                // A first launch has no checkpoint.
            } catch {
                checkpointUnreadable = true
            }
        }
    }

    func scan(now: Date) -> AgentSnapshot {
        scanTime = now
        var seen = Set<URL>()
        let claudeOK = scan(claudeJournals, provider: .claude, seen: &seen)
        let codexOK = scan(codexJournals, provider: .codex, seen: &seen)
        if let answer, !hasChanged, seen == visible, now < answerEnds, now >= answerFrom {
            let savedOK = saveCheckpoint(now)
            return AgentSnapshot(runs: answer.runs, reliable: claudeOK && codexOK && savedOK && !checkpointUnreadable)
        }
        let visibleOwners = Set(seen.compactMap { cursors[$0]?.owner })
        let missingOwners = Set(cursors.values.map(\.owner)).subtracting(visibleOwners)
        markMissingOwners(missingOwners)
        cursors = cursors.filter { seen.contains($0.key) }

        var runs = Array(activity.runs.values)
        let codexTurns = Dictionary(grouping: runs.filter { $0.provider == Provider.codex.rawValue }) {
            $0.id.split(separator: ":").dropLast().joined(separator: ":")
        }
        for (thread, child) in activity.codexChildren {
            let observed = codexTurns["codex:" + thread] ?? []
            let ongoing = observed.contains { $0.state == .running || $0.state == .waiting }
            let latest = observed.filter { $0.updatedAt >= child.updatedAt }.max { $0.updatedAt < $1.updatedAt }
            if !ongoing, let latest, isTerminal(latest.state) {
                activity.codexChildren[thread] = AgentRun(
                    id: child.id, provider: child.provider, state: latest.state, updatedAt: latest.updatedAt
                )
            } else if !ongoing && latest == nil {
                runs.append(child)
            }
        }

        activity.runs = activity.runs.filter { retain($0.value) }
        activity.codexChildren = activity.codexChildren.filter { retain($0.value) }
        activity.pendingInputs = activity.pendingInputs.filter { key, _ in
            activity.runs[key]?.state == .waiting
        }
        let savedOK = saveCheckpoint(now)
        let displayed = runs.filter(keep).map { run in
            let stale = run.state == .running && now.timeIntervalSince(run.updatedAt) >= quietInterval
            return AgentRun(
                id: run.id, provider: run.provider, state: stale ? .unknown : run.state, updatedAt: run.updatedAt,
                sessionID: run.sessionID.flatMap { visibleOwners.contains($0) ? $0 : nil }
            )
        }
        let result = AgentSnapshot(
            runs: displayed.sorted { $0.updatedAt == $1.updatedAt ? $0.id < $1.id : $0.updatedAt > $1.updatedAt },
            reliable: claudeOK && codexOK && savedOK && !checkpointUnreadable
        )
        (answer, visible, hasChanged, answerFrom) = (result, seen, false, now)
        answerEnds = nextChange(runs, after: now)
        return result
    }

    // When time alone changes the answer: work that went quiet, or ended long enough ago.
    private func nextChange(_ runs: [AgentRun], after now: Date) -> Date {
        var next = Date.distantFuture
        for run in runs {
            for age in [quietInterval, terminalHistory, initialHistory] {
                let date = run.updatedAt.addingTimeInterval(age)
                if date >= now, date < next { next = date }
            }
        }
        return next
    }

    private func scan(_ index: JournalIndex, provider: Provider, seen: inout Set<URL>) -> Bool {
        guard let found = index.recent(initialHistory, now: scanTime) else { return false }
        var readable = found.isReadable
        for journal in found.journals {
            seen.insert(journal.url)
            do {
                if try !read(journal.url, provider: provider, size: journal.size, modified: journal.modified, identity: journal.identity) { readable = false }
            } catch { readable = false }
        }
        return readable
    }

    private func read(_ url: URL, provider: Provider, size: UInt64, modified: Date, identity: JournalIndex.Identity) throws -> Bool {
        let previous = cursors[url]
        if let previous, previous.identity == identity, previous.offset == size, previous.modified == modified {
            return !previous.gap && !previous.discardUntilNewline
        }

        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var cursor: Cursor
        if let previous, previous.identity == identity, previous.offset > 0, previous.offset <= size,
           try previous.anchor == anchor(handle, offset: previous.offset) {
            cursor = previous
            cursor.modified = modified
        } else {
            guard let owner = try owner(for: url, provider: provider, handle: handle) else { return false }
            cursor = Cursor(identity: identity, owner: owner, modified: modified)
            if size > bootstrapBytes {
                cursor.startedMidFile = true
                cursor.offset = size - bootstrapBytes
                cursor.discardUntilNewline = true
            }
        }

        try handle.seek(toOffset: cursor.offset)
        let limit = min(size, cursor.offset + readBudget)
        var readOffset = cursor.offset
        var line = Data()
        while readOffset < limit {
            let nextSize = Int(min(limit - readOffset, 65_536))
            guard let chunk = try handle.read(upToCount: nextSize), !chunk.isEmpty else { break }
            var start = chunk.startIndex
            while start < chunk.endIndex {
                let newline = chunk[start...].firstIndex(of: 10)
                let end = newline ?? chunk.endIndex
                if !cursor.discardUntilNewline {
                    if line.count + end - start > maximumLineBytes {
                        cursor.gap = true
                        cursor.discardUntilNewline = true
                        line.removeAll(keepingCapacity: false)
                    } else {
                        line.append(contentsOf: chunk[start..<end])
                    }
                }
                guard let newline else { break }
                if cursor.discardUntilNewline {
                    cursor.discardUntilNewline = false
                } else if !line.isEmpty {
                    switch process(line, provider: provider, cursor: &cursor) {
                    case .activity:
                        cursor.sawActivity = true
                    case .terminal:
                        cursor.sawActivity = true
                        cursor.gap = false
                    case .malformed:
                        cursor.gap = true
                    case .ignored:
                        break
                    }
                }
                line.removeAll(keepingCapacity: true)
                start = newline + 1
                cursor.offset = readOffset + UInt64(start - chunk.startIndex)
            }
            readOffset += UInt64(chunk.count)
        }
        if cursor.discardUntilNewline { cursor.offset = readOffset }
        if !cursor.sawActivity && cursor.offset > 0 {
            let id = provider == .codex ? codexID(cursor.owner, "unattributed") : cursor.owner
            set(id, provider: provider, state: .unknown, date: modified)
        }
        cursor.anchor = try anchor(handle, offset: cursor.offset)
        cursors[url] = cursor
        hasChanged = true
        return cursor.offset == size && !cursor.discardUntilNewline && !cursor.gap
    }

    private func anchor(_ handle: FileHandle, offset: UInt64) throws -> Int? {
        guard offset > 0 else { return nil }
        let count = min(offset, 64)
        try handle.seek(toOffset: offset - count)
        return try handle.read(upToCount: Int(count))?.hashValue
    }

    private func markMissingOwners(_ owners: Set<String>) {
        for owner in owners {
            let missing = activity.runs.values.filter { run in
                guard run.state == .running || run.state == .waiting else { return false }
                return run.id == owner || run.id.hasPrefix(owner + ":job:") || run.id.hasPrefix("codex:" + owner + ":")
            }
            for run in missing {
                set(run.id, provider: Provider(rawValue: run.provider) ?? .claude, state: .unknown, date: run.updatedAt)
            }
        }
    }

    private enum ParseResult {
        case activity, terminal, ignored, malformed
    }

    private func process(_ line: Data, provider: Provider, cursor: inout Cursor) -> ParseResult {
        if line.count == 1 && line.first == 13 { return .ignored }
        guard let row = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return .malformed }
        guard let date = date(row["timestamp"]), let type = row["type"] as? String else { return .ignored }
        switch provider {
        case .codex: return codex(row, type: type, date: date, cursor: &cursor)
        case .claude: return claude(row, type: type, date: date, owner: cursor.owner)
        }
    }

    private func codex(_ row: [String: Any], type: String, date: Date, cursor: inout Cursor) -> ParseResult {
        guard let payload = row["payload"] as? [String: Any], let event = payload["type"] as? String else {
            return .ignored
        }
        let thread = cursor.owner
        let prefix = "codex:" + thread + ":"
        if type == "response_item",
           ["function_call_output", "custom_tool_call_output"].contains(event),
           let call = identifier(payload["call_id"]) {
            let matches = activity.pendingInputs.keys.filter { $0.hasPrefix(prefix) }
            let resolved = matches.contains { resolve(call, id: $0, provider: .codex, date: date) }
            return resolved ? .activity : .ignored
        }
        guard type == "event_msg" else { return .ignored }
        if event == "item_completed", let item = payload["item"] as? [String: Any],
           item["type"] as? String == "SubAgentActivity" {
            observeCodexChild(item, date: date)
        } else if ["sub_agent_activity", "subagent_activity"].contains(event) {
            observeCodexChild(payload, date: date)
        }

        let explicitTurn = identifier(payload["turn_id"])
        let turn = explicitTurn ?? cursor.activeTurn ?? "current"
        let id = prefix + turn
        let terminal: Bool
        switch event {
        case "task_started", "turn_started":
            cursor.activeTurn = turn
            cursor.quotaReset = nil
            // A newer turn is an explicit retry or new request for this session.
            let superseded = activity.runs.values.filter { older in
                guard older.id != id, older.id.hasPrefix(prefix), older.updatedAt <= date else { return false }
                if case .rateLimited = older.state { return true }
                return false
            }
            for older in superseded {
                set(older.id, provider: .codex, state: .failed, date: older.updatedAt)
            }
            set(id, provider: .codex, state: .running, date: date)
            terminal = false
        case "task_complete", "turn_complete", "turn_aborted":
            let existing = activity.runs[id]?.state
            let error = payload["error"] as? [String: Any]
            let state = error.flatMap { codexErrorState($0, reset: cursor.quotaReset?.turn == turn ? cursor.quotaReset?.time : nil) }
                ?? existing.flatMap { isLimitationOrFailure($0) ? $0 : nil }
                ?? (event == "turn_aborted" ? .failed : .finished)
            set(id, provider: .codex, state: state, date: date)
            if case .rateLimited = state {
                // A quota snapshot can arrive just after the terminal error.
                cursor.activeTurn = turn
            } else if cursor.activeTurn == turn {
                cursor.activeTurn = nil
            }
            terminal = true
        case "exec_approval_request", "apply_patch_approval_request", "request_permissions", "request_user_input", "elicitation_request":
            if payload["is_blocking"] as? Bool == false { return .ignored }
            cursor.activeTurn = turn
            let call = identifier(payload["call_id"]) ?? identifier(payload["approval_id"])
            waitFor(call, id: id, provider: .codex, date: date)
            terminal = false
        case "error":
            guard let state = codexErrorState(payload, reset: cursor.quotaReset?.turn == turn ? cursor.quotaReset?.time : nil) else {
                return .ignored
            }
            set(id, provider: .codex, state: state, date: date)
            if case .rateLimited = state { cursor.activeTurn = turn }
            terminal = true
        case "token_count":
            if let reset = codexReset(payload, after: date), explicitTurn != nil || cursor.activeTurn != nil {
                cursor.quotaReset = (turn, reset)
                if case .rateLimited = activity.runs[id]?.state {
                    set(id, provider: .codex, state: .rateLimited(reset: reset), date: date)
                    return .terminal
                }
            }
            fallthrough
        case "item_completed", "sub_agent_activity", "subagent_activity", "agent_message":
            // On launch the tail of a large journal may omit task_started.
            // Only turn-specific progress can establish a missing start, and it
            // must never reopen a known waiting, limited or completed turn.
            let recoverStart = cursor.startedMidFile && event == "item_completed"
                && explicitTurn != nil && activity.runs[id] == nil
            guard recoverStart || activity.runs[id]?.state == .running else { return .ignored }
            if cursor.activeTurn == nil { cursor.activeTurn = explicitTurn }
            set(id, provider: .codex, state: .running, date: date)
            terminal = false
        default:
            return .ignored
        }
        activity.runs.removeValue(forKey: prefix + "unattributed")
        return terminal ? .terminal : .activity
    }

    private func codexErrorState(_ row: [String: Any], reset: Date?) -> AgentRunState? {
        if row["will_retry"] as? Bool == true { return nil }
        let info = row["codex_error_info"]
        let category = info as? String ?? (info as? [String: Any])?.keys.first ?? ""
        switch category.lowercased().replacingOccurrences(of: "_", with: "") {
        case "usagelimitexceeded", "ratelimitexceeded":
            return .rateLimited(reset: reset)
        case "threadrollbackfailed", "activeturnnotsteerable":
            return nil
        default:
            return .failed
        }
    }

    private func codexReset(_ row: [String: Any], after date: Date) -> Date? {
        guard let limits = row["rate_limits"] as? [String: Any],
              limits["rate_limit_reached_type"] as? String == "rate_limit_reached" else { return nil }
        let windows = ["primary", "secondary"].compactMap { limits[$0] as? [String: Any] }
            .filter { ($0["used_percent"] as? Double ?? 0) >= 100 }
        let resets = windows.compactMap { self.date($0["resets_at"]) }.filter { $0 > date }
        return resets.count == windows.count ? resets.max() : nil
    }

    private func isLimitationOrFailure(_ state: AgentRunState) -> Bool {
        if case .rateLimited = state { return true }
        return state == .failed
    }

    private func observeCodexChild(_ row: [String: Any], date: Date) {
        guard scanTime.timeIntervalSince(date) <= initialHistory,
              let child = identifier(row["agent_thread_id"]), let kind = row["kind"] as? String,
              activity.codexChildren[child].map({ $0.updatedAt <= date }) ?? true else { return }
        let state: AgentRunState
        switch kind {
        case "started", "interacted": state = .unknown
        case "completed": state = .finished
        case "interrupted": state = .failed
        default: return
        }
        activity.codexChildren[child] = AgentRun(
            id: "codex-child:" + child, provider: Provider.codex.rawValue, state: state, updatedAt: date
        )
    }

    private func claude(_ row: [String: Any], type: String, date: Date, owner: String) -> ParseResult {
        if !owner.contains(":agent:"), row["isSidechain"] as? Bool == true { return .ignored }
        let message = row["message"] as? [String: Any]
        switch type {
        case "user":
            let root = owner.components(separatedBy: ":agent:")[0]
            if let origin = row["origin"] as? [String: Any], origin["kind"] as? String == "task-notification" {
                if let notification = message?["content"] as? String {
                    observeClaudeNotification(notification, root: root, date: date)
                }
                return .ignored
            }
            if let result = row["toolUseResult"] as? [String: Any] {
                if result["status"] as? String == "async_launched", let child = identifier(result["agentId"]) {
                    set(root + ":agent:" + child, provider: .claude, state: .running, date: date)
                }
                if let job = identifier(result["backgroundTaskId"]) ?? identifier(result["task_id"]) {
                    set(root + ":job:" + job, provider: .claude, state: .running, date: date)
                }
            }
            guard row["isMeta"] as? Bool != true, row["isCompactSummary"] as? Bool != true,
                  row["isVisibleInTranscriptOnly"] as? Bool != true, let content = message?["content"] else { return .ignored }
            if let blocks = content as? [[String: Any]],
               blocks.contains(where: { $0["type"] as? String == "tool_result" }) {
                for block in blocks where block["type"] as? String == "tool_result" {
                    if let call = identifier(block["tool_use_id"]) {
                        _ = resolve(call, id: owner, provider: .claude, date: date)
                    }
                }
                if activity.runs[owner]?.state == .waiting { return .ignored }
            } else if let text = content as? String,
                      text.hasPrefix("<local-command-") || text.hasPrefix("<task-notification>") {
                return .ignored
            }
            set(owner, provider: .claude, state: .running, date: date)
        case "assistant":
            if row["isApiErrorMessage"] as? Bool == true {
                if row["apiErrorStatus"] as? Int == 429 || row["apiErrorType"] as? String == "rate_limit_error" {
                    let quota = row["quotaLimits"] as? [String: Any]
                    let reset = quota?["status"] as? String == "rejected" ? self.date(quota?["resetsAt"]) : nil
                    set(owner, provider: .claude, state: .rateLimited(reset: reset.flatMap { $0 > date ? $0 : nil }), date: date)
                } else {
                    set(owner, provider: .claude, state: .failed, date: date)
                }
                return .terminal
            }
            switch message?["stop_reason"] as? String {
            case "end_turn":
                set(owner, provider: .claude, state: .finished, date: date)
                return .terminal
            case "tool_use":
                let blocks = message?["content"] as? [[String: Any]] ?? []
                let questions = blocks.filter {
                    $0["type"] as? String == "tool_use" && $0["name"] as? String == "AskUserQuestion"
                }
                if questions.isEmpty {
                    if activity.runs[owner]?.state != .waiting {
                        set(owner, provider: .claude, state: .running, date: date)
                    }
                } else {
                    for question in questions {
                        waitFor(identifier(question["id"]), id: owner, provider: .claude, date: date)
                    }
                }
            case "max_tokens", "stop_sequence":
                set(owner, provider: .claude, state: .unknown, date: date)
            default:
                return .ignored
            }
        case "api-request":
            guard let source = row["querySource"] as? String,
                  owner.contains(":agent:") ? source.hasPrefix("agent:") : ["sdk", "repl_main_thread"].contains(source),
                  activity.runs[owner]?.state != .waiting else { return .ignored }
            set(owner, provider: .claude, state: .running, date: date)
        case "system":
            guard row["subtype"] as? String == "stop_hook_summary",
                  row["preventedContinuation"] as? Bool == true else { return .ignored }
            set(owner, provider: .claude, state: .unknown, date: date)
        default:
            return .ignored
        }
        return .activity
    }

    private func observeClaudeNotification(_ text: String, root: String, date: Date) {
        guard text.hasPrefix("<task-notification>") else { return }
        // Provider-generated notifications put status metadata before the summary.
        let metadata = text.prefix(2_048).components(separatedBy: "<summary>")[0]
        func field(_ tag: String) -> String? {
            guard let start = metadata.range(of: "<" + tag + ">")?.upperBound,
                  let end = metadata[start...].range(of: "</" + tag + ">")?.lowerBound else { return nil }
            return String(metadata[start..<end])
        }
        guard let task = identifier(field("task-id")) else { return }
        let state: AgentRunState
        switch field("status") {
        case "completed": state = .finished
        case "failed", "stopped": state = .failed
        default: return
        }
        let agentID = root + ":agent:" + task
        let id = activity.runs[agentID] == nil ? root + ":job:" + task : agentID
        set(id, provider: .claude, state: state, date: date)
    }

    private func owner(for url: URL, provider: Provider, handle: FileHandle) throws -> String? {
        let fileName = url.deletingPathExtension().lastPathComponent
        switch provider {
        case .codex:
            try handle.seek(toOffset: 0)
            if let prefix = try handle.read(upToCount: 262_144),
               let end = prefix.firstIndex(of: 10),
               let row = try? JSONSerialization.jsonObject(with: prefix[..<end]) as? [String: Any],
               row["type"] as? String == "session_meta",
               let metadata = row["payload"] as? [String: Any],
               let id = identifier(metadata["id"]) ?? identifier(metadata["session_id"]) {
                if UUID(uuidString: id) != nil, let source = metadata["source"] as? String,
                   ["cli", "exec", "vscode"].contains(source), metadata["parent_thread_id"] as? String == nil {
                    resumableCodexIDs.insert(id)
                }
                return id
            }
            let suffix = String(fileName.suffix(36))
            if UUID(uuidString: suffix) != nil { return suffix }
            if fileName.hasPrefix("rollout-") { return identifier(String(fileName.dropFirst(8))) }
            return nil
        case .claude:
            if url.deletingLastPathComponent().lastPathComponent == "subagents" {
                var owner = url.deletingLastPathComponent().deletingLastPathComponent()
                while owner.deletingLastPathComponent().lastPathComponent == "subagents" {
                    owner = owner.deletingLastPathComponent().deletingLastPathComponent()
                }
                guard let root = identifier(owner.lastPathComponent),
                      fileName.hasPrefix("agent-"), let child = identifier(String(fileName.dropFirst(6))) else { return nil }
                return "claude:" + root + ":agent:" + child
            }
            return identifier(fileName).map { "claude:" + $0 }
        }
    }

    private func identifier(_ raw: Any?) -> String? {
        guard let str = raw as? String, !str.isEmpty, str.utf8.count <= 128,
              str.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                  (97...122).contains($0) || $0 == 45 || $0 == 95 }) else { return nil }
        return str
    }

    private func date(_ raw: Any?) -> Date? {
        if let seconds = raw as? Double, seconds >= 1_000_000_000, seconds < 31_536_000_000 {
            return Date(timeIntervalSince1970: seconds)
        }
        if let text = raw as? String {
            return fractionalISODate.date(from: text) ?? isoDate.date(from: text)
        }
        return nil
    }

    private func codexID(_ thread: String, _ turn: String) -> String { "codex:" + thread + ":" + turn }

    private func waitFor(_ call: String?, id: String, provider: Provider, date: Date) {
        guard set(id, provider: provider, state: .waiting, date: date), let call else { return }
        activity.pendingInputs[id, default: []].insert(call)
    }

    private func resolve(_ call: String, id: String, provider: Provider, date: Date) -> Bool {
        guard let run = activity.runs[id], run.state == .waiting, run.updatedAt <= date,
              activity.pendingInputs[id]?.remove(call) != nil else { return false }
        if activity.pendingInputs[id]?.isEmpty == true {
            set(id, provider: provider, state: .running, date: date)
        }
        return true
    }

    @discardableResult
    private func set(_ id: String, provider: Provider, state: AgentRunState, date: Date) -> Bool {
        if let existing = activity.runs[id] {
            guard existing.updatedAt <= date else { return false }
        } else if scanTime.timeIntervalSince(date) > initialHistory {
            return false
        }
        let thread = provider == .codex ? id.split(separator: ":").dropFirst().first.map(String.init) : nil
        let resume = thread.flatMap { resumableCodexIDs.contains($0) ? $0 : nil }
        activity.runs[id] = AgentRun(id: id, provider: provider.rawValue, state: state, updatedAt: date,
                                    sessionID: resume ?? activity.runs[id]?.sessionID)
        if state != .waiting { activity.pendingInputs.removeValue(forKey: id) }
        return true
    }

    private func isTerminal(_ state: AgentRunState) -> Bool { state == .finished || state == .failed }

    private func keep(_ run: AgentRun) -> Bool {
        !isTerminal(run.state) || scanTime.timeIntervalSince(run.updatedAt) <= terminalHistory
    }

    private func retain(_ run: AgentRun) -> Bool {
        !isTerminal(run.state) || scanTime.timeIntervalSince(run.updatedAt) <= initialHistory
    }

    private func saveCheckpoint(_ now: Date) -> Bool {
        let age = now.timeIntervalSince(checkpointAt)
        guard checkpoint != nil, age < 0 || age >= checkpointInterval, saved != activity else { return lastSaveWorked }
        checkpointAt = now
        lastSaveWorked = writeCheckpoint()
        return lastSaveWorked
    }

    /// Before quitting, whatever was written last.
    func finish() { if checkpoint != nil, saved != activity { _ = writeCheckpoint() } }

    private func writeCheckpoint() -> Bool {
        guard let checkpoint else { return true }
        do {
            try fileManager.createDirectory(at: checkpoint.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(activity).write(to: checkpoint, options: .atomic)
            saved = activity
            return true
        } catch {
            return false
        }
    }
}
