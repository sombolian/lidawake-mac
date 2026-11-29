// LidAwake — menu bar toggle for "keep the Mac awake with the lid closed"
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

/// What "100%" heat means: this Mac's CPU die sits around 37–40 °C at rest.
let normalCPU = 40.0
/// Battery is the part that suffers in a closed bag; this is a hard limit regardless of the % setting.
let batteryLimit = 45.0
/// Interval between heat checks, and how many checks in a row must be over the limit before cutting off
/// (so a few-second spike doesn't trip it).
let checkEvery: TimeInterval = 5
let tripAfterChecks = 3

// MARK: - Shell

@discardableResult
func run(_ path: String, _ args: [String]) -> (status: Int32, out: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    do { try p.run() } catch { return (-1, "\(error)") }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(decoding: data, as: UTF8.self))
}

func readSleepDisabled() -> Bool {
    for line in run(pmset, ["-g"]).out.split(separator: "\n") {
        let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
        if parts.count >= 2, parts[0] == "SleepDisabled" { return parts[1] == "1" }
    }
    return false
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
    var tripNote: String?
    var tripDate: Date?
    var lastSleepAttempt = Date.distantPast
    var idleHold: IOPMAssertionID?    // like `caffeinate -i`: no idle sleep while on
    var screenHold: IOPMAssertionID?  // like `caffeinate -d`: screen stays on while on
    var reading: (cpu: Double?, battery: Double?) = (nil, nil)
    let defaults = UserDefaults.standard

    var limitPercent: Int {
        get { defaults.object(forKey: "limitPercent") as? Int ?? 200 }
        set { defaults.set(newValue, forKey: "limitPercent") }
    }
    var cpuLimit: Double { normalCPU * Double(limitPercent) / 100 }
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
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            if let f = self.item.button?.window?.frame { print("ITEM_FRAME \(Int(f.minX)) \(Int(f.maxX))"); fflush(stdout) }
            self.item.menu = self.buildMenu()
            self.item.button?.performClick(nil)
        }
        return
        #endif

        if sleepDisabled && !permissionInstalled {
            // Already on from outside the app, but we couldn't turn it off when hot. Ask once.
            DispatchQueue.main.async { _ = self.installPermission(thenSet: nil) }
        }
    }

    // MARK: Heat loop

    func tick() {
        reading = Sensors.read()
        sleepDisabled = readSleepDisabled()
        if let reason = tooHotReason() {
            hotChecks += 1
            if sleepDisabled && hotChecks >= tripAfterChecks { trip(reason) }
        } else {
            hotChecks = 0
        }
        sleepIfLidClosed()
        updateIcon()
    }

    func tooHotReason() -> String? {
        if let c = reading.cpu, c >= cpuLimit {
            return String(format: "CPU at %.0f°C (%d%% of normal, limit %d%%)", c, Int(c / normalCPU * 100), limitPercent)
        }
        if let b = reading.battery, b >= batteryLimit {
            return String(format: "battery at %.0f°C (limit %.0f°C)", b, batteryLimit)
        }
        let ts = ProcessInfo.processInfo.thermalState
        if ts == .serious || ts == .critical { return "macOS reports \(thermalName(ts)) heat" }
        return nil
    }

    func trip(_ reason: String) {
        hotChecks = 0
        guard setSleepDisabled(false, interactive: false) else {
            notify("Too hot, but couldn't turn off lid-awake", reason + ". Open LidAwake to grant permission.")
            return
        }
        let time = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .short)
        tripNote = "Auto-turned off at \(time): \(reason)"
        tripDate = Date()
        notify("Lid-closed awake turned OFF", reason)
        sleepIfLidClosed()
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
        sleepDisabled = readSleepDisabled()
        updateIcon()
        if r.status != 0 && interactive { alert("Couldn't change the setting", r.out) }
        return sleepDisabled == on
    }

    /// One-time: lets this user run exactly `pmset -a disablesleep 0|1` without a password,
    /// so the toggle (and the heat cutoff) never has to ask again.
    func installPermission(thenSet on: Bool?) -> Bool {
        let a = NSAlert()
        a.messageText = "One-time setup"
        a.informativeText = """
        Changing lid-close sleep needs admin rights. LidAwake will ask for your password once and \
        add a rule allowing only "pmset -a disablesleep 0/1" without a password, so the toggle and \
        the heat cutoff work instantly from now on.

        Rule file: \(sudoersFile)
        """
        a.addButton(withTitle: "Continue")
        a.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn else { return false }

        let user = NSUserName()
        let tmp = NSTemporaryDirectory() + "lidawake.sudoers"
        let rule = "\(user) ALL=(root) NOPASSWD: \(pmset) -a disablesleep 0, \(pmset) -a disablesleep 1\n"
        do { try rule.write(toFile: tmp, atomically: true, encoding: .utf8) } catch {
            alert("Setup failed", "\(error)"); return false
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
            alert("Setup failed", err[NSAppleScript.errorMessage] as? String ?? "\(err)")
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
        if !sleepDisabled, let reason = tooHotReason() {
            alert("Too hot to turn on", "Let the Mac cool down first: \(reason).")
            return
        }
        if setSleepDisabled(!sleepDisabled, interactive: true), sleepDisabled { tripNote = nil; tripDate = nil }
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
        hold(&idleHold, kIOPMAssertionTypePreventUserIdleSystemSleep, sleepDisabled)
        hold(&screenHold, kIOPMAssertionTypePreventUserIdleDisplaySleep, sleepDisabled && keepScreenOn)
    }

    func updateIcon() {
        syncHolds() // every state change ends here, so the holds follow it
        let (badge, tip): (String, String)
        if sleepDisabled {
            (badge, tip) = ("sun.max.fill", "Stays AWAKE when the lid closes — click to turn off")
        } else if tripNote != nil {
            (badge, tip) = ("flame.fill", "Turned off because the Mac got too hot — click to turn back on")
        } else {
            (badge, tip) = ("moon.zzz.fill", "SLEEPS normally when the lid closes — click to keep awake")
        }
        item.button?.image = laptopIcon(badge: badge, description: tip)
        item.button?.toolTip = tip + "\nRight-click for options"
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
        let t = m.addItem(withTitle: "Stay awake with lid closed", action: #selector(toggle), keyEquivalent: "")
        t.target = self
        t.state = sleepDisabled ? .on : .off

        if let tripNote { m.addItem(info("⚠️ " + tripNote)) }
        m.addItem(.separator())

        if let c = reading.cpu {
            m.addItem(info(String(format: "CPU: %.0f°C  (%d%% of normal)", c, Int(c / normalCPU * 100))))
        }
        if let b = reading.battery {
            m.addItem(info(String(format: "Battery: %.0f°C  (cutoff %.0f°C)", b, batteryLimit)))
        }
        m.addItem(info("macOS heat level: \(thermalName(ProcessInfo.processInfo.thermalState))"))

        let safety = NSMenuItem(title: "Auto-off when CPU heat is above…", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for p in [150, 200, 250] {
            let i = sub.addItem(withTitle: String(format: "%d%% of normal (%.0f°C)", p, normalCPU * Double(p) / 100),
                                action: #selector(setLimit(_:)), keyEquivalent: "")
            i.target = self
            i.tag = p
            i.state = p == limitPercent ? .on : .off
        }
        safety.submenu = sub
        m.addItem(safety)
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

    @objc func setLimit(_ sender: NSMenuItem) { limitPercent = sender.tag; hotChecks = 0 }

    @objc func toggleScreen() { keepScreenOn.toggle(); syncHolds() }

    @objc func toggleLogin() {
        let s = SMAppService.mainApp
        do { s.status == .enabled ? try s.unregister() : try s.register() }
        catch { alert("Couldn't change login item", "\(error)") }
    }

    func thermalName(_ s: ProcessInfo.ThermalState) -> String {
        switch s {
        case .nominal: return "Normal"
        case .fair: return "Warm"
        case .serious: return "Hot"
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
        app.run()
    }
}
