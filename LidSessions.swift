import AppKit
import Foundation
import ServiceManagement

final class LidSessions {
    private weak var app: AppDelegate?
    private let defaults: UserDefaults
    private let activity = AgentActivityMonitor()
    private let automation: AutomationMonitor
    private let queue = DispatchQueue(label: "local.lidawake.observers", qos: .utility)
    private let statusQueue = DispatchQueue(label: "local.lidawake.status")
    private let devices: DeviceModules
    private let power: PowerModules
    private var policy = AwakePolicy()
    private var agentSnapshot: AgentSnapshot?
    private var automationSnapshot: AutomationSnapshot?
    private var observeInFlight = false
    private var agentStates: [String: AgentRunState] = [:]
    private var haveAgentBaseline = false
    private var lastStatus = ""
    private var statusWrittenAt = Date.distantPast
    private var powerSample = MacPower.read()
    private var closed = false
    private var inputSeenAt = Date.distantPast
    private var lidTimer: Timer?
    private var lidNotifications: LidHardwareObserver?
    private var systemSleeping = false
    private var observerTimer: Timer?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var optionHeldUntil: Date?
    private var thermalLockout = false
    private var pendingSleep: SleepReason?
    private var pendingSleepAttempt = Date.distantPast
    private var pendingSleepAccepted = false
    private var pendingSleepSince = Date.distantPast
    private var armDate = Date.distantPast
    private var precedingUnknown: [String: Date] = [:]
    private var observedAt = Date.distantPast
    private var agentTriggerHeld = false
    private var resetResumeID: String?
    private var closedAt: Date?
    private var sleptWithLidClosed = false
    private var keptAwakeWhileClosed = false
    private var bagAssertions: [String] = []
    private var fadedTimer = false
    private var statusNotice: String?
    private var rateCheckAt = Date.distantPast
    private var powerSettingsAt = Date.distantPast
    private var virtualDisplay: UnsafeMutableRawPointer?
    private var displayAttempted = false
    private var displayCheckUntil = Date.distantPast
    private(set) var decision = AwakeDecision(closedHold: false, idleHold: false, reasons: [], sleepReason: nil)

    private static let ownedKey = "lidawakeManagedClosedHold"

    init(app: AppDelegate) {
        self.app = app
        defaults = app.defaults
        automation = AutomationMonitor(defaults: app.defaults)
        devices = DeviceModules(defaults: app.defaults)
        power = PowerModules(defaults: app.defaults, run: run)
        defaults.register(defaults: [
            "finishAgents": false, "optionClose": true, "agentStatus": true, "batteryBudget": 15,
            "idleMinutes": 5, "armWiFiACOnly": true, "armScheduleStart": "22:00",
            "armScheduleEnd": "07:00", "closeSoundVolume": 0.5
        ])
        devices.report = { [weak self] in self?.record($0) }
        devices.sleepPreparationChanged = { [weak self] in self?.refresh() }
        devices.capsLockRequested = { [weak self] on in
            guard let self else { return }
            self.systemSleeping = true
            self.sampleLid()
            if on { self.arm(self.preferredMode, interactive: false) }
            else { self.disarm(interactive: false) }
        }
        power.report = { [weak self] in self?.record($0) }
    }

    var preferredMode: AwakeMode {
        if defaults.bool(forKey: "finishAgents") { return .agents }
        if defaults.bool(forKey: "finishJobs") { return .jobs }
        if defaults.bool(forKey: "sleepWhenIdle") { return .idle }
        return .indefinite
    }

    var openLidHold: Bool { decision.idleHold }
    var displayHold: Bool {
        !closed || (defaults.bool(forKey: "agentScreen") && DeviceModules.agentScreenAvailable)
    }
    var isArmed: Bool { policy.mode != nil || decision.closedHold || app?.sleepDisabled == true }
    var upcomingSleep: Date? { policy.sleepAt ?? policy.completionAt }

    func start() {
        guard let app else { return }
        closed = LidHardware.read() ?? false
        if app.sleepDisabled {
            if defaults.bool(forKey: Self.ownedKey) {
                _ = applyClosedHold(false, interactive: false)
            } else {
                policy.arm(.indefinite, untilOpen: false)
            }
        } else {
            defaults.removeObject(forKey: Self.ownedKey)
        }
        if !closed { power.restoreInterruptedSettings() }
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(center.addObserver(forName: NSWorkspace.willSleepNotification,
                                                      object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            if LidHardware.read() == true || self.closed {
                self.closedAt = self.closedAt ?? Date()
                self.sleptWithLidClosed = true
            }
            if let reason = self.pendingSleep {
                self.pendingSleep = nil
                self.pendingSleepAccepted = false
                self.record(reason.rawValue)
            }
        })
        workspaceObservers.append(center.addObserver(forName: NSWorkspace.didWakeNotification,
                                                      object: nil, queue: .main) { [weak self] _ in
            self?.didWake()
        })
        let lid = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.sampleLid() }
        lidNotifications = LidHardwareObserver { [weak self] in self?.sampleLid() }
        let observation = Timer(timeInterval: 3, repeats: true) { [weak self] _ in self?.observe() }
        RunLoop.main.add(lid, forMode: .common)
        RunLoop.main.add(observation, forMode: .common)
        lidTimer = lid
        observerTimer = observation
        observe()
        refresh()
    }

    func arm(_ mode: AwakeMode, interactive: Bool, untilOpen: Bool = false) {
        guard let app else { return }
        if app.heatProtection, let reason = app.tooHotReason() {
            if interactive { app.alert("Your Mac Is Too Hot", reason) }
            return
        }
        let oldMode = policy
        let oldArmDate = armDate
        let oldUnknown = precedingUnknown
        let wasLockedOut = thermalLockout
        devices.cancelSleepPreparation()
        pendingSleep = nil
        pendingSleepAccepted = false
        _ = power.cancelWake()
        armDate = Date()
        captureHistoricalUnknown()
        thermalLockout = false
        policy.arm(mode, untilOpen: untilOpen)
        app.clearTrip()
        guard applyClosedHold(true, interactive: interactive) else {
            policy = oldMode
            armDate = oldArmDate
            precedingUnknown = oldUnknown
            thermalLockout = wasLockedOut
            return
        }
        refresh()
    }

    func disarm(interactive: Bool) {
        devices.cancelSleepPreparation()
        pendingSleep = nil
        pendingSleepAccepted = false
        optionHeldUntil = nil
        policy.disarm(automatic: automaticHolds())
        app?.clearTrip()
        _ = power.cancelWake()
        _ = applyClosedHold(false, interactive: interactive, takeOwnership: true)
        refresh()
    }

    func keepAwake(minutes: Int?) {
        pendingSleep = nil
        policy.keepIdleAwake(until: minutes.map { Date().addingTimeInterval(Double($0) * 60) })
        refresh()
    }

    func stopKeepAwake() {
        policy.stopIdleAwake()
        refresh()
    }

    func setSleepTimer(minutes: Int?) {
        pendingSleep = nil
        pendingSleepAccepted = false
        devices.cancelSleepPreparation()
        devices.setFade(progress: nil)
        fadedTimer = false
        policy.sleepAt = minutes.map { Date().addingTimeInterval(Double($0) * 60) }
        refresh()
    }

    func refresh() {
        guard let app else { return }
        let now = Date()
        if now.timeIntervalSince(inputSeenAt) >= 2 {
            powerSample = MacPower.read()
            inputSeenAt = now
        }
        var inputs = currentInputs(now)
        policy.batteryBudget = defaults.bool(forKey: "batteryBudgetEnabled")
            ? min(80, max(1, defaults.integer(forKey: "batteryBudget"))) : nil
        policy.idleThreshold = Double(min(240, max(1, defaults.integer(forKey: "idleMinutes")))) * 60
        if policy.mode == .idle, let summary = automationSnapshot,
           summary.connectionsActive || !summary.connectionsKnown {
            inputs = AwakeInputs(now: inputs.now, closed: inputs.closed, onAC: inputs.onAC,
                                 battery: inputs.battery, agents: inputs.agents,
                                 jobs: summary.connectionsActive ? .active : .unknown,
                                 idleFor: inputs.idleFor, automatic: inputs.automatic,
                                 actualHold: inputs.actualHold)
        }
        decision = policy.update(inputs)
        if let scheduled = resetDecision(inputs) { decision = scheduled }
        if app.resumePending && !decision.closedHold { app.clearTrip() }
        if let reason = decision.sleepReason, pendingSleep != reason {
            pendingSleep = reason
            pendingSleepSince = now
            pendingSleepAccepted = false
        }
        if let reason = pendingSleep {
            let renewedMode: AwakeMode?
            switch reason {
            case .agentsFinished where inputs.agents != .complete || inputs.jobs != .complete:
                renewedMode = .agents
            case .jobsFinished where inputs.jobs != .complete || inputs.agents != .complete:
                renewedMode = .jobs
            case .idle where inputs.agents != .complete || inputs.jobs != .complete || inputs.idleFor < policy.idleThreshold:
                renewedMode = .idle
            case .rateLimit where !defaults.bool(forKey: "sleepUntilReset") || !inputs.onAC
                || !power.hasFutureWake(now: now) || inputs.jobs != .complete
                || snapshotHasWorkOtherThanRateLimits():
                _ = power.cancelWake()
                renewedMode = .agents
            default:
                renewedMode = nil
            }
            if let renewedMode {
                policy.reopenForWork(renewedMode)
                decision = policy.update(inputs)
            }
        }
        let shouldHold = decision.closedHold || optionHeldUntil != nil
        if shouldHold {
            if pendingSleep != nil { devices.cancelSleepPreparation() }
            pendingSleep = nil
            pendingSleepAccepted = false
            if !app.sleepDisabled, !app.resumePending, !app.heatProtection || app.tooHotReason() == nil {
                _ = applyClosedHold(true, interactive: false)
            }
        } else if pendingSleep == nil {
            _ = applyClosedHold(false, interactive: false)
        }
        updateEffects(now)
        tryPendingSleep(now)
        app.updateIcon()
        publishStatus()
    }

    private func currentInputs(_ now: Date) -> AwakeInputs {
        let jobs: WorkState
        if let snapshot = automationSnapshot {
            jobs = snapshot.jobsActive ? .active : (snapshot.jobsKnown ? .complete : .unknown)
        } else {
            jobs = .unknown
        }
        return AwakeInputs(now: now, closed: closed, onAC: powerSample.onAC, battery: powerSample.battery,
                           agents: agentWork(), jobs: jobs, idleFor: LidHardware.idleSeconds(),
                           automatic: automaticHolds(), actualHold: app?.sleepDisabled == true)
    }

    private func automaticHolds() -> Set<String> {
        guard !thermalLockout else { return [] }
        var holds = automationSnapshot?.holds ?? []
        if defaults.bool(forKey: "armWhilePluggedIn"), powerSample.onAC { holds.insert("Connected to power") }
        if defaults.bool(forKey: "homeServer") { holds.insert("Home Server") }
        if defaults.bool(forKey: "armWhileAgents") {
            let work = agentWork()
            if work == .active { agentTriggerHeld = true }
            if work == .complete { agentTriggerHeld = false }
            if agentTriggerHeld { holds.insert("Agents are working") }
        } else {
            agentTriggerHeld = false
        }
        return holds
    }

    private func agentWork() -> WorkState {
        guard let snapshot = agentSnapshot else { return .unknown }
        let relevant = snapshot.runs.filter { run in
            run.state != .unknown || precedingUnknown[run.id] != run.updatedAt
        }
        if relevant.contains(where: { run in
            switch run.state {
            case .running, .waiting, .rateLimited: return true
            default: return false
            }
        }) { return .active }
        if !snapshot.reliable || relevant.contains(where: { $0.state == .unknown }) { return .unknown }
        return .complete
    }

    private func captureHistoricalUnknown() {
        precedingUnknown.removeAll()
        guard defaults.bool(forKey: "ignoreHistoricalUnknown") else { return }
        let cutoff = armDate.addingTimeInterval(-1_800)
        precedingUnknown = Dictionary((agentSnapshot?.runs ?? []).filter {
            $0.state == .unknown && $0.updatedAt < cutoff
        }.map { ($0.id, $0.updatedAt) }, uniquingKeysWith: max)
    }

    private func sampledAgentWorkWasObserved() {
        guard policy.mode == .agents, let snapshot = agentSnapshot else { return }
        let completedSinceArming = snapshot.runs.contains {
            ($0.state == .finished || $0.state == .failed) && $0.updatedAt > armDate
        }
        if completedSinceArming { policy.markWorkObserved() }
    }

    private func observe() {
        guard !observeInFlight else { return }
        observeInFlight = true
        let now = Date(), ac = powerSample.onAC, lidClosed = closed
        queue.async { [weak self] in
            guard let self else { return }
            let agents = self.activity.scan(now: now)
            let active = agents.runs.contains { $0.state == .running || $0.state == .waiting }
            let commands = self.automation.readCommands()
            let automated = self.automation.scan(now: now, onAC: ac, lidClosed: lidClosed, agentsWorking: active)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.observeInFlight = false
                self.agentSnapshot = agents
                self.automationSnapshot = automated
                self.observedAt = now
                self.sampledAgentWorkWasObserved()
                self.noteAgentChanges(agents)
                for command in commands {
                    if command == "arm" { self.arm(self.preferredMode, interactive: false) }
                    if command == "disarm" { self.disarm(interactive: false) }
                }
                self.refresh()
            }
        }
    }

    private func sampleLid() {
        guard let actual = LidHardware.read() else { return }
        let now = Date()
        if closed != actual {
            closed = actual
            if actual {
                closedAt = now
                keptAwakeWhileClosed = app?.sleepDisabled == true
                sleptWithLidClosed = false
                bagAssertions = defaults.bool(forKey: "bagCheck") && !keptAwakeWhileClosed
                    ? blockingAssertions() : []
                if optionHeldUntil != nil && policy.mode == nil {
                    armDate = now
                    captureHistoricalUnknown()
                    thermalLockout = false
                    policy.arm(preferredMode, untilOpen: true)
                }
            } else {
                reportBagCheck(now)
                closedAt = nil
                pendingSleep = nil
                pendingSleepAccepted = false
                _ = power.cancelWake()
            }
            optionHeldUntil = nil
            refresh()
            devices.lidChanged(closed: actual, armed: app?.sleepDisabled == true)
        } else if !closed {
            let flags = NSEvent.modifierFlags.intersection([.option, .control, .shift, .command])
            if flags == .option, defaults.bool(forKey: "optionClose"), let app,
               app.permissionInstalled, !app.resumePending, !app.heatProtection || app.tooHotReason() == nil {
                let starting = optionHeldUntil == nil
                optionHeldUntil = now.addingTimeInterval(0.8)
                if starting { refresh() }
            } else if let deadline = optionHeldUntil, now >= deadline {
                optionHeldUntil = nil
                refresh()
            }
        }
    }

    private func applyClosedHold(_ enabled: Bool, interactive: Bool, takeOwnership: Bool = false) -> Bool {
        guard let app else { return false }
        if enabled {
            if app.sleepDisabled { return true }
            defaults.set(true, forKey: Self.ownedKey)
            guard app.setSleepDisabled(true, interactive: interactive) else {
                defaults.removeObject(forKey: Self.ownedKey)
                return false
            }
        } else {
            guard defaults.bool(forKey: Self.ownedKey) || takeOwnership else { return !app.sleepDisabled }
            guard !app.sleepDisabled || app.setSleepDisabled(false, interactive: interactive) else { return false }
            defaults.removeObject(forKey: Self.ownedKey)
        }
        return true
    }

    private func updateEffects(_ now: Date) {
        let armed = app?.sleepDisabled == true
        updateAgentScreen(now: now, armed: armed)
        devices.update(closed: closed, armed: armed)
        if closed && armed { keptAwakeWhileClosed = true }
        if now.timeIntervalSince(powerSettingsAt) >= 5 {
            powerSettingsAt = now
            power.updateBatterySettings(
                lowPower: closed && armed && !powerSample.onAC && defaults.bool(forKey: "lowPowerClosed"),
                suppressWakes: closed && (armed || pendingSleep != nil) && !powerSample.onAC
                    && defaults.bool(forKey: "sleepMeansSleep"))
        }
        if let deadline = policy.sleepAt, defaults.bool(forKey: "fadeSleepAudio") {
            let remaining = deadline.timeIntervalSince(now)
            if remaining <= 20 {
                fadedTimer = true
                devices.setFade(progress: min(1, max(0, 1 - remaining / 20)))
            }
        } else if fadedTimer && pendingSleep != .timer {
            devices.setFade(progress: nil)
            fadedTimer = false
        }
    }

    private func tryPendingSleep(_ now: Date) {
        guard !systemSleeping, let reason = pendingSleep,
              now.timeIntervalSince(pendingSleepAttempt) >= 5 else { return }
        if reason == .agentsFinished || reason == .jobsFinished || reason == .idle || reason == .rateLimit {
            guard now.timeIntervalSince(observedAt) < 3 else {
                observe()
                return
            }
        }
        if reason.urgent {
            devices.cancelSleepPreparation()
        } else if now.timeIntervalSince(pendingSleepSince) < 90 {
            guard devices.prepareForSleep() else { return }
        } else if !pendingSleepAccepted {
            devices.cancelSleepPreparation()
            record("Sleeping with any remaining selected volumes still mounted.")
        }
        pendingSleepAttempt = now
        guard applyClosedHold(false, interactive: false) else {
            devices.cancelSleepPreparation()
            record("Could not restore normal sleep.")
            return
        }
        app?.syncHolds()
        let result = run("/usr/bin/pmset", ["sleepnow"])
        if result.status == 0 {
            if !pendingSleepAccepted { record("Requested sleep. \(reason.rawValue).") }
            pendingSleepAccepted = true
        } else {
            devices.cancelSleepPreparation()
            record("macOS declined the sleep request.")
        }
    }

    private func snapshotHasWorkOtherThanRateLimits() -> Bool {
        guard let snapshot = agentSnapshot, snapshot.reliable else { return true }
        return snapshot.runs.contains { run in
            if run.state == .unknown, precedingUnknown[run.id] == run.updatedAt { return false }
            return run.state == .running || run.state == .waiting || run.state == .unknown
        }
    }

    private func resetDecision(_ input: AwakeInputs) -> AwakeDecision? {
        guard input.now.timeIntervalSince(rateCheckAt) >= 15,
              defaults.bool(forKey: "sleepUntilReset"), input.closed, input.onAC, input.jobs == .complete,
              policy.mode == .agents, let snapshot = agentSnapshot, snapshot.reliable,
              input.automatic.isEmpty else { return nil }
        rateCheckAt = input.now
        var resets: [(Date, AgentRun)] = []
        for agent in snapshot.runs where agent.state != .unknown || precedingUnknown[agent.id] != agent.updatedAt {
            switch agent.state {
            case .failed, .finished:
                break
            case .rateLimited(let reset?):
                if reset > input.now { resets.append((reset, agent)) }
            default:
                return nil
            }
        }
        guard let (date, agent) = resets.min(by: { $0.0 < $1.0 }),
              power.scheduleWake(at: date, now: input.now) else { return nil }
        resetResumeID = agent.provider == "Codex" ? agent.sessionID : nil
        return policy.sleepForReset(input)
    }

    private func didWake() {
        systemSleeping = false
        devices.wake()
        inputSeenAt = .distantPast
        powerSettingsAt = .distantPast
        if power.wakeReached(now: Date()) {
            app?.notify("Usage limit reset", "Your Mac woke at the scheduled reset time.")
            if defaults.bool(forKey: "resumeCodexAtReset"), let id = resetResumeID,
               UUID(uuidString: id) != nil {
                arm(.agents, interactive: false, untilOpen: closed)
                DispatchQueue.global(qos: .utility).async { [weak self] in self?.resumeCodex(id) }
            }
            resetResumeID = nil
        }
        sampleLid()
        observe()
        refresh()
    }

    private func resumeCodex(_ id: String) {
        let candidates = ["/opt/homebrew/bin/codex", "/usr/local/bin/codex"]
        guard let path = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return }
        let result = run(path, ["queue", "--thread", id, "--message", "Continue the previous task.", "--resume"])
        if result.status != 0 || result.out.localizedCaseInsensitiveContains("warning") {
            DispatchQueue.main.async { [weak self] in
                self?.record("Codex needs you to resume the session.")
            }
        }
    }

    private func noteAgentChanges(_ snapshot: AgentSnapshot) {
        let next = Dictionary(snapshot.runs.map { ($0.id, $0.state) }, uniquingKeysWith: { _, current in current })
        if haveAgentBaseline {
            for agent in snapshot.runs where agentStates[agent.id] != agent.state {
                switch agent.state {
                case .waiting:
                    if defaults.bool(forKey: "agentNotifications") {
                        app?.notify("\(agent.provider) needs you", "The session is waiting for your input.")
                    }
                case .finished, .failed:
                    if defaults.bool(forKey: "agentNotifications"), agentStates[agent.id] != nil {
                        let finished = agent.state == .finished
                        app?.notify("\(agent.provider) \(finished ? "finished" : "stopped")",
                                    finished ? "A tracked run finished." : "A tracked run reported an error.")
                    }
                default:
                    break
                }
            }
        }
        haveAgentBaseline = true
        if agentStates != next {
            agentStates = next
            let state: String
            if snapshot.runs.contains(where: { $0.state == .waiting }) { state = "waiting" }
            else if agentWork() == .active { state = "active" }
            else if snapshot.runs.contains(where: { $0.state == .failed }) { state = "failed" }
            else if agentWork() == .complete, !snapshot.runs.isEmpty { state = "finished" }
            else { state = "unknown" }
            devices.setAgentLight(state)
        }
    }

    func panelSnapshot() -> LidAwakeSnapshot {
        var snapshot = LidAwakeSnapshot()
        if pendingSleep != nil { snapshot.status = .ending }
        else if app?.sleepDisabled == true { snapshot.status = .armed }
        else if app?.resumePending == true { snapshot.status = .cooling }
        else if decision.idleHold { snapshot.status = .open }
        else if app?.tripNote != nil { snapshot.status = .stoppedForHeat }
        snapshot.preferredMode = preferredMode
        snapshot.mode = policy.mode
        snapshot.sessionReason = pendingSleep?.rawValue ?? decision.reasons.first
        snapshot.timer = policy.sleepAt
        snapshot.completion = policy.completionAt
        snapshot.openUntil = policy.openLidDeadline
        snapshot.battery = powerSample.battery
        snapshot.pluggedIn = powerSample.onAC
        snapshot.batteryBudget = policy.batteryBudget
        snapshot.batteryUsed = policy.batteryUsed
        snapshot.thermalState = app?.thermalName(ProcessInfo.processInfo.thermalState) ?? "Unknown"
        snapshot.cpuTemperature = app?.reading.cpu.map { Int($0.rounded()) }
        snapshot.batteryTemperature = app?.reading.battery.map { Int($0.rounded()) }
        snapshot.notice = app?.tripNote ?? statusNotice ?? automationSnapshot?.notices.first
        if defaults.bool(forKey: "agentStatus") {
            if let agentSnapshot {
                snapshot.activity = PanelActivity(runs: agentSnapshot.runs, reliable: agentSnapshot.reliable)
            } else {
                snapshot.loadingAgents = true
            }
        }
        return snapshot
    }

    private func statusLines() -> [String] {
        var lines = decision.reasons
        if let percent = powerSample.battery {
            var battery = "Battery \(percent)%"
            if let budget = policy.batteryBudget {
                battery += " · Used \(policy.batteryUsed) of \(budget)%"
            }
            lines.append(battery)
        }
        if defaults.bool(forKey: "agentStatus") {
            let recent = (agentSnapshot?.runs ?? [])
                .filter { $0.state == .running || $0.state == .waiting || $0.state == .unknown
                    || Date().timeIntervalSince($0.updatedAt) < 3600 }
                .sorted { $0.updatedAt > $1.updatedAt }
            if recent.isEmpty { lines.append("No recent agent work") }
            for (offset, run) in recent.prefix(12).enumerated() {
                let label: String
                switch run.state {
                case .running: label = "Running"
                case .waiting: label = "Waiting for you"
                case .finished: label = "Done"
                case .failed: label = "Failed"
                case .rateLimited: label = "Usage limit"
                case .unknown: label = "Status unavailable"
                }
                lines.append("\(run.provider) \(offset + 1) · \(label)")
            }
            if agentSnapshot?.reliable == false { lines.append("Some agent status is unavailable") }
        }
        if let date = upcomingSleep {
            lines.append("Sleep in \(max(0, Int(ceil(date.timeIntervalSinceNow)))) seconds")
        }
        if let statusNotice { lines.append(statusNotice) }
        lines.append(contentsOf: automationSnapshot?.notices ?? [])
        return lines
    }

    private func reportBagCheck(_ now: Date) {
        guard defaults.bool(forKey: "bagCheck"), let date = closedAt, !sleptWithLidClosed,
              !keptAwakeWhileClosed, now.timeIntervalSince(date) > 60 else { return }
        let minutes = max(1, Int(now.timeIntervalSince(date) / 60))
        let explanation = bagAssertions.isEmpty ? "" : " Active sleep holds: \(bagAssertions.joined(separator: ", "))."
        app?.notify("Your Mac stayed awake", "It was closed for about \(minutes) minutes without a sleep event." + explanation)
    }

    private func blockingAssertions() -> [String] {
        let output = run("/usr/bin/pmset", ["-g", "assertions"])
        guard output.status == 0 else { return [] }
        let types = ["PreventSystemSleep", "PreventUserIdleSystemSleep", "NetworkClientActive",
                     "ExternalMedia", "BackgroundTask"]
        let values = output.out.split(separator: "\n").compactMap { line -> String? in
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count == 2, fields[1] == "1" else { return nil }
            return String(fields[0])
        }
        return types.filter(values.contains)
    }

    private func record(_ text: String) {
        statusNotice = text
        app?.log(text)
    }

    private func publishStatus() {
        let status = ([app?.sleepDisabled == true ? "LidAwake is armed" : "LidAwake is off"] + statusLines())
            .joined(separator: "\n")
        let now = Date()
        guard status != lastStatus || now.timeIntervalSince(statusWrittenAt) >= 12 else { return }
        lastStatus = status
        statusWrittenAt = now
        statusQueue.async { [weak self] in self?.automation.writeStatus(status) }
    }

    func settingsChanged() {
        powerSettingsAt = .distantPast
        if !defaults.bool(forKey: "sleepUntilReset") { _ = power.cancelWake() }
        observe()
        refresh()
    }

    func allowSetting(_ key: String, value: Any) -> Bool {
        guard let enabled = value as? Bool else { return true }
        switch key {
        case "lowPowerClosed", "sleepMeansSleep", "sleepUntilReset":
            return !enabled || power.authorize()
        case "stayOffOnOpen", "stayOffOnPower":
            let onOpen = key == "stayOffOnOpen" ? enabled : defaults.bool(forKey: "stayOffOnOpen")
            let onPower = key == "stayOffOnPower" ? enabled : defaults.bool(forKey: "stayOffOnPower")
            let value = onOpen ? (onPower ? "%00" : "%01") : (onPower ? "%02" : nil)
            return (!enabled || power.authorize()) && power.setBootPreference(value)
        case "homeServer":
            if enabled {
                if app?.permissionInstalled == false && app?.installPermission(thenSet: nil) != true { return false }
                do {
                    if SMAppService.mainApp.status != .enabled {
                        try SMAppService.mainApp.register()
                        defaults.set(true, forKey: "homeServerOwnsLogin")
                    }
                } catch { record("Could not register LidAwake at login.") }
                let fileVault = run("/usr/bin/fdesetup", ["status"]).out.contains("FileVault is On")
                record(fileVault ? "FileVault needs an unlock before Home Server can start."
                       : "Home Server starts again after macOS login.")
            } else if defaults.bool(forKey: "homeServerOwnsLogin") {
                do {
                    try SMAppService.mainApp.unregister()
                    defaults.removeObject(forKey: "homeServerOwnsLogin")
                } catch { record("Could not restore the previous login setting.") }
            }
            return true
        case "restartAfterPowerLoss":
            return (!enabled || power.authorize()) && power.setRestartAfterPowerLoss(enabled)
        case "capsLockControl":
            if enabled { devices.requestCapsLockAccess() }
            return !enabled || DeviceModules.capsLockAvailable
        case "agentScreen":
            if enabled && defaults.bool(forKey: "passwordAfterClose") {
                app?.alert("Choose a lid setting", "Disable Password After Close before enabling Agent Screen.")
                return false
            }
            return true
        case "passwordAfterClose":
            if enabled && defaults.bool(forKey: "agentScreen") {
                app?.alert("Choose a lid setting", "Disable Agent Screen before enabling Password After Close.")
                return false
            }
            return true
        default:
            return true
        }
    }

    func cleaningLock() {
        if !devices.startCleaningLock() { devices.requestAccessibility() }
    }

    func previewSound() {
        devices.previewCloseSound()
    }

    func checkAgentScreen() {
        displayCheckUntil = Date().addingTimeInterval(20)
        displayAttempted = false
        updateAgentScreen(now: Date(), armed: app?.sleepDisabled == true)
        guard DeviceModules.agentScreenAvailable || virtualDisplay != nil else {
            app?.alert("Agent Screen needs a display", "This Mac could not create a virtual display. Connect an external display and try again.")
            return
        }
        devices.requestAgentScreenAccess()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.devices.verifyAgentScreen() }
    }

    private func updateAgentScreen(now: Date, armed: Bool) {
        guard (armed && defaults.bool(forKey: "agentScreen")) || now < displayCheckUntil else {
            if let virtualDisplay { LidAwakeRemoveDisplay(virtualDisplay) }
            virtualDisplay = nil
            displayAttempted = false
            return
        }
        guard !DeviceModules.agentScreenAvailable, virtualDisplay == nil, !displayAttempted else { return }
        displayAttempted = true
        if LidAwakeCanCreateDisplay() { virtualDisplay = LidAwakeCreateDisplay() }
        if virtualDisplay == nil { record("Agent Screen could not create a virtual display.") }
    }

    func thermalCutoff() {
        optionHeldUntil = nil
        pendingSleep = nil
        pendingSleepAccepted = false
        devices.cancelSleepPreparation()
        devices.setFade(progress: nil)
        fadedTimer = false
        _ = power.cancelWake()
        power.restoreInterruptedSettings()
    }

    func stopAfterThermalLimit() {
        policy.disarm(automatic: automaticHolds())
        thermalLockout = true
        thermalCutoff()
    }

    func powerChangedExternally() {
        defaults.removeObject(forKey: Self.ownedKey)
        policy.disarm(automatic: automaticHolds())
        optionHeldUntil = nil
        pendingSleep = nil
        pendingSleepAccepted = false
        devices.cancelSleepPreparation()
        record("macOS sleep settings were changed outside LidAwake.")
    }

    func cleanup() {
        lidTimer?.invalidate()
        lidNotifications = nil
        observerTimer?.invalidate()
        workspaceObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        if let app, app.sleepDisabled, defaults.bool(forKey: Self.ownedKey) {
            _ = applyClosedHold(false, interactive: false)
        }
        power.restoreInterruptedSettings()
        _ = power.cancelWake()
        devices.cleanup()
        if let virtualDisplay { LidAwakeRemoveDisplay(virtualDisplay) }
        statusQueue.sync { automation.writeStatus("LidAwake is not running") }
    }
}
