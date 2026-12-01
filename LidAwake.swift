// LidAwake: a menu bar switch to keep the Mac awake with the lid closed
// (pmset disablesleep), with a heat safety that turns it back off.
//
// Left-click the menu bar icon: toggle on/off.
// Right-click (or ctrl-click): readings, safety level, login item, quit.

import AppKit
import ServiceManagement
import IOKit.pwr_mgt

// MARK: - Settings

let pmset = "/usr/bin/pmset"
let sudoBin = "/usr/bin/sudo"
let sudoersFile = "/etc/sudoers.d/lidawake"

/// What "100%" heat means: the CPU die at rest (~40 °C). Everyday use sits around 55–65 °C (150%),
/// and a burst of heavy work reaches 80 °C+ (200%) within seconds without the fans even starting.
let normalCPU = 40.0
/// CPU cutoff levels in the menu, as % of normal. Apple Silicon is built to run up to about 100 °C under
/// load and throttles itself beyond that, so 250% only trips on real, sustained heat.
let cutoffLevels: [(percent: Int, name: String)] = [
    (200, "Strict"),       // can pause during heavy work
    (225, "Cautious"),
    (250, "Recommended"),
    (275, "Maximum"),      // about where the chip throttles itself
]
let recommendedPercent = 250
/// Battery is the part that suffers in a closed bag; this is a hard limit regardless of the % setting.
let batteryLimit = 45.0
let checkEvery: TimeInterval = 5
/// Over the limit for 30 s in a row before cutting off, so bursts of heavy work don't trip it.
let tripAfterChecks = 6
/// Cooled down (CPU 15 °C under the cutoff, battery 5 °C under its limit) for 60 s before switching back on.
let resumeAfterChecks = 12
let coolMargin = 15.0
/// If it overheats again and again, stop switching back on by itself.
let maxAutoResumesPerHour = 3
let logFile = NSHomeDirectory() + "/Library/Logs/LidAwake.log"

// MARK: - Shell

@discardableResult
func run(_ path: String, _ args: [String]) -> (status: Int32, out: String) {
    var temporaryPath = Array((NSTemporaryDirectory() + "lidawake-command.XXXXXX").utf8CString)
    let descriptor = mkstemp(&temporaryPath)
    guard descriptor >= 0 else { return (-1, "Could not create command output storage.") }
    _ = unlink(&temporaryPath)
    let output = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    defer { try? output.close() }

    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    p.standardOutput = output
    p.standardError = output
    let exited = DispatchSemaphore(value: 0)
    p.terminationHandler = { _ in exited.signal() }
    do { try p.run() } catch { return (-1, "\(error)") }
    let timeout: TimeInterval = path.hasSuffix("/codex") ? 30 : 3
    if exited.wait(timeout: .now() + timeout) == .timedOut {
        if p.isRunning { _ = kill(p.processIdentifier, SIGTERM) }
        if exited.wait(timeout: .now() + 0.2) == .timedOut, p.isRunning {
            _ = kill(p.processIdentifier, SIGKILL)
        }
        return (-1, "Command timed out.")
    }
    try? output.seek(toOffset: 0)
    let data = (try? output.read(upToCount: 1_048_576)) ?? Data()
    return (p.terminationStatus, String(decoding: data, as: UTF8.self))
}

func readSleepDisabled() -> Bool {
    readSleepDisabledState() ?? false
}

func readSleepDisabledState() -> Bool? {
    let result = run(pmset, ["-g"])
    guard result.status == 0 else { return nil }
    for line in result.out.split(separator: "\n") {
        let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
        if parts.count >= 2, parts[0] == "SleepDisabled" { return parts[1] == "1" }
    }
    return nil
}

func lidIsClosed() -> Bool {
    run("/usr/sbin/ioreg", ["-r", "-k", "AppleClamshellState", "-d", "1"]).out
        .contains("\"AppleClamshellState\" = Yes")
}

// MARK: - Temperature sensors (IOHIDEventSystem, no root needed on Apple Silicon)

enum Sensors {
    typealias CreateF = @convention(c) (CFAllocator?) -> Unmanaged<CFTypeRef>?
    typealias SetMatchF = @convention(c) (CFTypeRef, CFDictionary) -> Int32
    typealias CopySvcF = @convention(c) (CFTypeRef) -> Unmanaged<CFArray>?
    typealias CopyPropF = @convention(c) (CFTypeRef, CFString) -> Unmanaged<CFTypeRef>?
    typealias CopyEvtF = @convention(c) (CFTypeRef, Int64, Int32, Int64) -> Unmanaged<CFTypeRef>?
    typealias GetFloatF = @convention(c) (CFTypeRef, Int32) -> Double

    static let lib = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW)
    static func sym<T>(_ name: String) -> T? {
        guard let lib, let s = dlsym(lib, name) else { return nil }
        return unsafeBitCast(s, to: T.self)
    }
    static let create: CreateF? = sym("IOHIDEventSystemClientCreate")
    static let setMatch: SetMatchF? = sym("IOHIDEventSystemClientSetMatching")
    static let copySvc: CopySvcF? = sym("IOHIDEventSystemClientCopyServices")
    static let copyProp: CopyPropF? = sym("IOHIDServiceClientCopyProperty")
    static let copyEvt: CopyEvtF? = sym("IOHIDServiceClientCopyEvent")
    static let getFloat: GetFloatF? = sym("IOHIDEventGetFloatValue")

    static let client: CFTypeRef? = {
        guard let create, let setMatch, let c = create(kCFAllocatorDefault)?.takeRetainedValue() else { return nil }
        _ = setMatch(c, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
        return c
    }()

    /// Hottest CPU/SoC die sensor and hottest battery sensor, in °C.
    static func read() -> (cpu: Double?, battery: Double?) {
        guard let client, let copySvc, let copyProp, let copyEvt, let getFloat,
              let services = copySvc(client)?.takeRetainedValue() as? [AnyObject] else { return (nil, nil) }
        var cpu: Double?, battery: Double?
        for s in services {
            guard let name = copyProp(s, "Product" as CFString)?.takeRetainedValue() as? String,
                  let event = copyEvt(s, 15 /* temperature */, 0, 0)?.takeRetainedValue() else { continue }
            let t = getFloat(event, 15 << 16)
            guard t > 0, t < 150 else { continue } // drop bogus readings
            if name.contains("tdie") { cpu = max(cpu ?? t, t) }
            else if name.contains("battery") { battery = max(battery ?? t, t) }
        }
        return (cpu, battery)
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {
    var item: NSStatusItem!
    var sleepDisabled = false
    var hotChecks = 0
    var coolChecks = 0
    var tripNote: String?
    var tripDate: Date?
    var resumePending = false // was on before a heat cutoff: switch back on once cooled
    var resumeDates: [Date] = []
    var lastSleepAttempt = Date.distantPast
    var idleHold: IOPMAssertionID?    // like `caffeinate -i`: no idle sleep while on
    var screenHold: IOPMAssertionID?  // like `caffeinate -d`: screen stays on while on
    var reading: (cpu: Double?, battery: Double?) = (nil, nil)
    let defaults = UserDefaults.standard
    lazy var sessions = LidSessions(app: self)
    lazy var moduleSettings = ModuleSettings(defaults: defaults, sessions: sessions)
    private var sessionControlStarted = false

    // New key on purpose: the old "limitPercent" defaulted to a too-strict 200%.
    var limitPercent: Int {
        get { defaults.object(forKey: "cutoffPercent") as? Int ?? recommendedPercent }
        set { defaults.set(newValue, forKey: "cutoffPercent") }
    }
    var cpuLimit: Double { normalCPU * Double(limitPercent) / 100 }
    var heatProtection: Bool {
        get { defaults.object(forKey: "heatProtection") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "heatProtection") }
    }
    var keepScreenOn: Bool {
        get { defaults.object(forKey: "keepScreenOn") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "keepScreenOn") }
    }
    var permissionInstalled: Bool { FileManager.default.fileExists(atPath: sudoersFile) }

    func applicationDidFinishLaunching(_ note: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])

        if defaults.object(forKey: "didFirstRun") == nil {
            defaults.set(true, forKey: "didFirstRun")
            try? SMAppService.mainApp.register() // the safety only works while the app runs
        }

        sleepDisabled = readSleepDisabled()
        tick()
        Timer.scheduledTimer(withTimeInterval: checkEvery, repeats: true) { [weak self] _ in self?.tick() }

        #if SCREENSHOT // build with -D SCREENSHOT: pops the menu open for README screenshots
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            if let f = self.item.button?.window?.frame { print("ITEM_FRAME \(Int(f.minX)) \(Int(f.maxX))"); fflush(stdout) }
            let menu = self.buildMenu()
            func dump(_ m: NSMenu, _ indent: String) {
                for i in m.items where !i.isSeparatorItem {
                    print(indent + (i.state == .on ? "[x] " : "    ") + i.title)
                    if let sub = i.submenu { dump(sub, indent + "        ") }
                }
            }
            dump(menu, ""); fflush(stdout)
            self.item.menu = menu
            // Once the menu is open, print its window id so it can be captured on its own (screencapture -l).
            RunLoop.main.add(Timer(timeInterval: 0.5, repeats: false) { _ in
                let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
                for w in list where (w[kCGWindowOwnerPID as String] as? Int32) == getpid() {
                    print("WINDOW \(w[kCGWindowNumber as String] ?? 0) layer \(w[kCGWindowLayer as String] ?? 0)")
                }
                fflush(stdout)
            }, forMode: .common)
            self.item.button?.performClick(nil)
        }
        return
        #endif

        sessionControlStarted = true
        sessions.start()
        if ProcessInfo.processInfo.arguments.contains("--show-settings") {
            moduleSettings.show()
        }

        if sleepDisabled && !permissionInstalled {
            // Already on from outside the app, but we couldn't turn it off when hot. Ask once.
            DispatchQueue.main.async { _ = self.installPermission(thenSet: nil) }
        }
    }

    func applicationWillTerminate(_ note: Notification) {
        if sessionControlStarted { sessions.cleanup() }
    }

    // MARK: Heat loop

    func tick() {
        reading = Sensors.read()
        #if TESTHOOKS // build with -D TESTHOOKS: CPU °C is read from $LIDAWAKE_FAKE_CPU (a file) to test cutoff/resume
        if let f = ProcessInfo.processInfo.environment["LIDAWAKE_FAKE_CPU"],
           let t = Double((try? String(contentsOfFile: f, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") {
            reading.cpu = t
        }
        #endif
        if let actual = readSleepDisabledState() {
            let wasDisabled = sleepDisabled
            sleepDisabled = actual
            if sessionControlStarted && wasDisabled && !actual { sessions.powerChangedExternally() }
        }
        if !heatProtection {
            hotChecks = 0; coolChecks = 0
        } else if let reason = tooHotReason() {
            hotChecks += 1; coolChecks = 0
            if sleepDisabled && hotChecks >= tripAfterChecks { trip(reason) }
        } else {
            hotChecks = 0
            coolChecks = resumePending && isCooledDown() ? coolChecks + 1 : 0
            if coolChecks >= resumeAfterChecks { resumeAfterCooling() }
        }
        sleepIfLidClosed()
        if sessionControlStarted { sessions.refresh() }
        updateIcon()
    }

    func isCooledDown() -> Bool {
        let ts = ProcessInfo.processInfo.thermalState
        return (reading.cpu ?? 0) < cpuLimit - coolMargin
            && (reading.battery ?? 0) < batteryLimit - 5
            && (ts == .nominal || ts == .fair)
    }

    func tooHotReason() -> String? {
        if let c = reading.cpu, c >= cpuLimit {
            return String(format: "The CPU reached %.0f°C", c)
        }
        if let b = reading.battery, b >= batteryLimit {
            return String(format: "The battery reached %.0f°C", b)
        }
        let ts = ProcessInfo.processInfo.thermalState
        if ts == .serious || ts == .critical { return "macOS reported a high system temperature" }
        return nil
    }

    func trip(_ reason: String) {
        hotChecks = 0
        guard setSleepDisabled(false, interactive: false) else {
            notify("LidAwake Couldn't Pause", reason + ", but LidAwake doesn't have permission to change the sleep setting. Open LidAwake to finish setup.")
            return
        }
        tripNote = "Paused at \(now()). \(reason)."
        tripDate = Date()
        resumePending = true
        coolChecks = 0
        if sessionControlStarted { sessions.thermalCutoff() }
        log("cutoff: \(reason)")
        notify("LidAwake Paused", reason + ". LidAwake will turn back on when your Mac cools down.")
        sleepIfLidClosed()
    }

    func resumeAfterCooling() {
        resumeDates = resumeDates.filter { Date().timeIntervalSince($0) < 3600 }
        if resumeDates.count >= maxAutoResumesPerHour {
            resumePending = false
            if sessionControlStarted { sessions.stopAfterThermalLimit() }
            tripNote = "Turned off at \(now()) after repeated overheating."
            log("kept off: too many cutoffs in an hour")
            notify("LidAwake Turned Off", "Your Mac overheated several times in the last hour. Click the menu bar icon to turn LidAwake back on.")
            return
        }
        let r = reading
        guard setSleepDisabled(true, interactive: false) else { return }
        resumeDates.append(Date())
        clearTrip()
        log(String(format: "resumed: cooled to CPU %.0f°C, battery %.0f°C", r.cpu ?? 0, r.battery ?? 0))
        notify("LidAwake Is Back On", String(format: "Your Mac has cooled down. CPU %.0f°C, battery %.0f°C.", r.cpu ?? 0, r.battery ?? 0))
    }

    func clearTrip() {
        tripNote = nil
        tripDate = nil
        resumePending = false
        coolChecks = 0
    }

    func now() -> String { DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .short) }

    func log(_ s: String) {
        let line = ISO8601DateFormatter().string(from: Date()) + "  " + s + "\n"
        if let h = FileHandle(forWritingAtPath: logFile) { h.seekToEndOfFile(); h.write(Data(line.utf8)); h.closeFile() }
        else { try? line.write(toFile: logFile, atomically: true, encoding: .utf8) }
    }

    /// Lid already shut when we turned the setting off: closing it again isn't possible, so sleep now.
    /// Called right after a heat cutoff and retried from tick() for a few minutes in case it didn't take.
    func sleepIfLidClosed() {
        guard !sleepDisabled, let tripDate, Date().timeIntervalSince(tripDate) < 300,
              Date().timeIntervalSince(lastSleepAttempt) >= 30, lidIsClosed() else { return }
        lastSleepAttempt = Date()
        run(pmset, ["sleepnow"])
    }

    // MARK: Switching

    @discardableResult
    func setSleepDisabled(_ on: Bool, interactive: Bool) -> Bool {
        if !permissionInstalled {
            guard interactive else { return false }
            return installPermission(thenSet: on)
        }
        let r = run(sudoBin, ["-n", pmset, "-a", "disablesleep", on ? "1" : "0"])
        guard let actual = readSleepDisabledState() else { return false }
        sleepDisabled = actual
        updateIcon()
        if r.status != 0 && interactive { alert("Couldn't Change the Sleep Setting", r.out) }
        return sleepDisabled == on
    }

    /// One-time: lets this user run exactly `pmset -a disablesleep 0|1` without a password,
    /// so the toggle (and the heat cutoff) never has to ask again.
    func installPermission(thenSet on: Bool?) -> Bool {
        let a = NSAlert()
        a.messageText = "Allow LidAwake to Change Sleep Settings"
        a.informativeText = """
        Keeping your Mac awake with the lid closed needs administrator permission. You'll be asked \
        for your password once. LidAwake then adds a rule that lets it run only \
        "pmset -a disablesleep", so it can switch instantly and pause when your Mac gets too hot.

        The rule is saved in \(sudoersFile).
        """
        a.addButton(withTitle: "Continue")
        a.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn else { return false }

        let user = NSUserName()
        let tmp = NSTemporaryDirectory() + "lidawake.sudoers"
        let rule = "\(user) ALL=(root) NOPASSWD: \(pmset) -a disablesleep 0, \(pmset) -a disablesleep 1\n"
        do { try rule.write(toFile: tmp, atomically: true, encoding: .utf8) } catch {
            alert("Setup Failed", "\(error)"); return false
        }
        var shell = "/usr/sbin/visudo -cf '\(tmp)' && /usr/bin/install -m 0440 -o root -g wheel '\(tmp)' '\(sudoersFile)'"
        if let on { shell += " && \(pmset) -a disablesleep \(on ? 1 : 0)" }
        let script = "do shell script \"\(shell)\" with administrator privileges"
        var err: NSDictionary?
        NSAppleScript(source: script)?.executeAndReturnError(&err)
        try? FileManager.default.removeItem(atPath: tmp)
        sleepDisabled = readSleepDisabled()
        updateIcon()
        if let err, (err[NSAppleScript.errorNumber] as? Int) != -128 { // -128 = user cancelled
            alert("Setup Failed", err[NSAppleScript.errorMessage] as? String ?? "\(err)")
        }
        return permissionInstalled && (on == nil || sleepDisabled == on)
    }

    // MARK: UI

    @objc func clicked() {
        let e = NSApp.currentEvent
        if e?.type == .rightMouseUp || e?.modifierFlags.contains(.control) == true {
            item.menu = buildMenu()
            item.button?.performClick(nil)
            item.menu = nil
        } else {
            toggle()
        }
    }

    @objc func toggle() {
        sleepDisabled = readSleepDisabled()
        if sessions.isArmed { sessions.disarm(interactive: true) }
        else { sessions.arm(sessions.preferredMode, interactive: true) }
    }

    /// Hold / release the caffeinate-style assertions so they always match the on/off state.
    /// Released before a heat cutoff puts the Mac to sleep.
    func syncHolds() {
        func hold(_ id: inout IOPMAssertionID?, _ type: String, _ want: Bool) {
            if want, id == nil {
                var new = IOPMAssertionID(0)
                if IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                               "LidAwake: staying awake" as CFString, &new) == kIOReturnSuccess { id = new }
            } else if !want, let old = id {
                IOPMAssertionRelease(old)
                id = nil
            }
        }
        let idle = sessionControlStarted && sessions.openLidHold
        let displayAllowed = !sessionControlStarted || sessions.displayHold
        hold(&idleHold, kIOPMAssertionTypePreventUserIdleSystemSleep, sleepDisabled || idle)
        hold(&screenHold, kIOPMAssertionTypePreventUserIdleDisplaySleep,
             (sleepDisabled || idle) && keepScreenOn && displayAllowed)
    }

    func updateIcon() {
        syncHolds() // every state change ends here, so the holds follow it
        let (badge, tip): (String, String)
        if sleepDisabled {
            (badge, tip) = ("sun.max.fill", "LidAwake is on. Your Mac stays awake when the lid is closed.")
        } else if sessionControlStarted && sessions.openLidHold {
            (badge, tip) = ("sun.max.fill", "LidAwake is preventing idle sleep with the lid open.")
        } else if resumePending {
            (badge, tip) = ("flame.fill", "LidAwake is paused because your Mac got too hot. It turns back on when it cools down.")
        } else if tripNote != nil {
            (badge, tip) = ("flame.fill", "LidAwake is off after repeated overheating. Click to turn it back on.")
        } else {
            (badge, tip) = ("moon.zzz.fill", "LidAwake is off. Your Mac sleeps when the lid is closed.")
        }
        item.button?.image = laptopIcon(badge: badge, description: tip)
        item.button?.toolTip = tip + "\nClick to switch. Right-click for more options."
    }

    /// Laptop + a small badge beside it (☀ awake, 🌙 sleeps, 🔥 heat cutoff), as one template image.
    func laptopIcon(badge: String, description: String) -> NSImage? {
        guard let lap = NSImage(systemSymbolName: "laptopcomputer", accessibilityDescription: description)?
                .withSymbolConfiguration(.init(pointSize: 14, weight: .medium)),
              let b = NSImage(systemSymbolName: badge, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 10, weight: .bold)) else { return nil }
        let gap = 1.5, h = max(lap.size.height, b.size.height)
        let img = NSImage(size: NSSize(width: lap.size.width + gap + b.size.width, height: h), flipped: false) { _ in
            lap.draw(at: NSPoint(x: 0, y: (h - lap.size.height) / 2), from: .zero, operation: .sourceOver, fraction: 1)
            b.draw(at: NSPoint(x: lap.size.width + gap, y: (h - b.size.height) / 2 + 1), from: .zero, operation: .sourceOver, fraction: 1)
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = description
        return img
    }

    func buildMenu() -> NSMenu {
        let m = NSMenu()
        let t = m.addItem(withTitle: "Stay Awake When Lid Is Closed", action: #selector(toggle), keyEquivalent: "")
        t.target = self
        t.state = sleepDisabled ? .on : .off

        if sessionControlStarted {
            for line in sessions.menuLines() { m.addItem(info(line)) }
            m.addItem(.separator())
            m.addItem(withTitle: "Finish Agent Work, Then Sleep", action: #selector(armForAgents),
                      keyEquivalent: "").target = self
            m.addItem(withTitle: "Finish Jobs, Then Sleep", action: #selector(armForJobs),
                      keyEquivalent: "").target = self
            m.addItem(withTitle: "Sleep When Idle", action: #selector(armForIdle),
                      keyEquivalent: "").target = self
            m.addItem(withTitle: "Keep Awake Indefinitely With Lid Closed", action: #selector(armIndefinitely),
                      keyEquivalent: "").target = self
            addTimers(to: m)
            m.addItem(withTitle: "Lock Input for Cleaning", action: #selector(cleaningLock),
                      keyEquivalent: "").target = self
            m.addItem(withTitle: "Settings…", action: #selector(showSettings),
                      keyEquivalent: ",").target = self
        }

        if let tripNote {
            m.addItem(info(tripNote))
            if resumePending {
                m.addItem(info(coolChecks > 0
                    ? "Turning back on in about \(Int(Double(resumeAfterChecks - coolChecks) * checkEvery)) seconds"
                    : String(format: "Turns back on when the CPU is below %.0f°C", cpuLimit - coolMargin)))
                m.addItem(withTitle: "Keep LidAwake Off", action: #selector(stayOff), keyEquivalent: "").target = self
            }
        }
        m.addItem(.separator())

        if let c = reading.cpu {
            m.addItem(info(String(format: "CPU: %.0f°C (%d%% of normal)", c, Int(c / normalCPU * 100))))
        }
        if let b = reading.battery {
            m.addItem(info(String(format: "Battery: %.0f°C", b)))
        }
        m.addItem(info("System Temperature: \(thermalName(ProcessInfo.processInfo.thermalState))"))

        m.addItem(.separator())

        let prot = m.addItem(withTitle: "Heat Protection", action: #selector(toggleProtection), keyEquivalent: "")
        prot.target = self
        prot.state = heatProtection ? .on : .off

        if heatProtection {
            let safety = NSMenuItem(title: String(format: "Heat Limit: %d%% (%.0f°C)", limitPercent, cpuLimit),
                                    action: nil, keyEquivalent: "")
            let sub = NSMenu()
            for level in cutoffLevels {
                let title = String(format: "%@ (%d%%, %.0f°C)", level.name, level.percent, normalCPU * Double(level.percent) / 100)
                let i = sub.addItem(withTitle: title, action: #selector(setLimit(_:)), keyEquivalent: "")
                i.target = self
                i.tag = level.percent
                i.state = level.percent == limitPercent ? .on : .off
            }
            sub.addItem(.separator())
            sub.addItem(info(String(format: "Also pauses if the battery reaches %.0f°C", batteryLimit)))
            safety.submenu = sub
            m.addItem(safety)
        }
        m.addItem(.separator())

        let screen = m.addItem(withTitle: "Keep Screen On While Awake", action: #selector(toggleScreen), keyEquivalent: "")
        screen.target = self
        screen.state = keepScreenOn ? .on : .off

        let login = m.addItem(withTitle: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        m.addItem(withTitle: "Quit LidAwake", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q").target = NSApp
        return m
    }

    func info(_ s: String) -> NSMenuItem {
        let i = NSMenuItem(title: s, action: nil, keyEquivalent: "")
        i.isEnabled = false
        return i
    }

    private func addTimers(to menu: NSMenu) {
        let keepAwake = NSMenuItem(title: "Keep Awake With Lid Open", action: nil, keyEquivalent: "")
        let hold = NSMenu()
        let titles = [(30, "30 minutes"), (60, "1 hour"), (120, "2 hours"), (240, "4 hours"), (0, "Indefinitely")]
        for (minutes, title) in titles {
            let item = hold.addItem(withTitle: title, action: #selector(beginIdleHold(_:)), keyEquivalent: "")
            item.tag = minutes
            item.target = self
        }
        let cancelHold = hold.addItem(withTitle: "Stop Keep Awake", action: #selector(beginIdleHold(_:)),
                                      keyEquivalent: "")
        cancelHold.tag = -1
        cancelHold.target = self
        keepAwake.submenu = hold
        menu.addItem(keepAwake)

        let timer = NSMenuItem(title: "Sleep Timer", action: nil, keyEquivalent: "")
        let times = NSMenu()
        for (minutes, title) in [(15, "15 minutes"), (30, "30 minutes"), (60, "1 hour"), (0, "Cancel Sleep Timer")] {
            let item = times.addItem(withTitle: title, action: #selector(beginSleepTimer(_:)), keyEquivalent: "")
            item.tag = minutes
            item.target = self
        }
        times.addItem(withTitle: "Custom…", action: #selector(customSleepTimer), keyEquivalent: "").target = self
        timer.submenu = times
        menu.addItem(timer)
    }

    @objc private func armForAgents() { sessions.arm(.agents, interactive: true) }
    @objc private func armForJobs() { sessions.arm(.jobs, interactive: true) }
    @objc private func armForIdle() { sessions.arm(.idle, interactive: true) }
    @objc private func armIndefinitely() { sessions.arm(.indefinite, interactive: true) }
    @objc private func cleaningLock() { sessions.cleaningLock() }
    @objc private func showSettings() { moduleSettings.show() }
    @objc private func beginIdleHold(_ sender: NSMenuItem) {
        if sender.tag < 0 { sessions.stopKeepAwake() }
        else { sessions.keepAwake(minutes: sender.tag == 0 ? nil : sender.tag) }
    }
    @objc private func beginSleepTimer(_ sender: NSMenuItem) {
        sessions.setSleepTimer(minutes: sender.tag == 0 ? nil : sender.tag)
    }
    @objc private func customSleepTimer() {
        let dialog = NSAlert()
        dialog.messageText = "When should your Mac sleep?"
        let value = NSTextField(frame: NSRect(x: 0, y: 0, width: 150, height: 24))
        value.placeholderString = "Minutes"
        dialog.accessoryView = value
        dialog.addButton(withTitle: "Start Timer")
        dialog.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard dialog.runModal() == .alertFirstButtonReturn else { return }
        guard let minutes = Int(value.stringValue), (1...1440).contains(minutes) else {
            alert("Invalid Sleep Timer", "Enter a whole number of minutes from 1 to 1440.")
            return
        }
        sessions.setSleepTimer(minutes: minutes)
    }

    @objc func setLimit(_ sender: NSMenuItem) { limitPercent = sender.tag; hotChecks = 0 }

    @objc func toggleScreen() { keepScreenOn.toggle(); syncHolds() }

    @objc func stayOff() { sessions.disarm(interactive: false) }

    @objc func toggleProtection() {
        heatProtection.toggle()
        hotChecks = 0
        log("heat protection \(heatProtection ? "on" : "off")")
        // Turning protection off while paused for heat: the user wants it on regardless.
        if !heatProtection, resumePending, setSleepDisabled(true, interactive: true) { clearTrip() }
        updateIcon()
    }

    @objc func toggleLogin() {
        let s = SMAppService.mainApp
        do { s.status == .enabled ? try s.unregister() : try s.register() }
        catch { alert("Couldn't Change Login Item", "\(error)") }
    }

    func thermalName(_ s: ProcessInfo.ThermalState) -> String {
        switch s {
        case .nominal: return "Normal"
        case .fair: return "Elevated"
        case .serious: return "High"
        case .critical: return "Critical"
        @unknown default: return "Unknown"
        }
    }

    func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
    }

    func notify(_ title: String, _ text: String) {
        let esc = { (s: String) in s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") }
        run("/usr/bin/osascript", ["-e", "display notification \"\(esc(text))\" with title \"\(esc(title))\" sound name \"Funk\""])
    }
}

@main
enum Main {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        signal(SIGTERM, SIG_IGN)
        let stop = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        stop.setEventHandler { app.terminate(nil) }
        stop.resume()
        withExtendedLifetime(stop) { app.run() }
    }
}
