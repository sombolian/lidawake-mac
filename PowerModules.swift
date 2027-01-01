import AppKit
import Foundation
import IOKit
import IOKit.ps

struct MacPower {
    let onAC: Bool
    let battery: Int?

    static func read() -> MacPower {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else {
            return MacPower(onAC: true, battery: nil)
        }
        let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?
        let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] ?? []
        let levels = list.compactMap { entry -> Int? in
            guard let state = IOPSGetPowerSourceDescription(info, entry)?.takeUnretainedValue() as? [String: Any],
                  state[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = state[kIOPSCurrentCapacityKey] as? Int,
                  let maximum = state[kIOPSMaxCapacityKey] as? Int, maximum > 0 else { return nil }
            return min(100, max(0, Int((100 * Double(current) / Double(maximum)).rounded())))
        }
        return MacPower(onAC: source != kIOPSBatteryPowerValue, battery: levels.first)
    }
}

enum LidHardware {
    static func read() -> Bool? {
        property(service: "IOPMrootDomain", key: "AppleClamshellState") as? Bool
    }

    static func idleSeconds() -> TimeInterval {
        guard let idle = property(service: "IOHIDSystem", key: "HIDIdleTime") as? UInt64 else { return 0 }
        return Double(idle) / 1_000_000_000
    }

    /// The same value `pmset -g` prints, without starting it.
    static func sleepDisabled() -> Bool? {
        property(service: "IOPMrootDomain", key: "SleepDisabled") as? Bool
    }

    // Both are there from the start of the Mac to its end, so they are looked up once.
    private static var entries: [String: io_service_t] = [:]

    private static func property(service: String, key: String) -> Any? {
        let entry = entries[service] ?? IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(service))
        guard entry != IO_OBJECT_NULL else { return nil }
        entries[service] = entry
        return IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }
}

final class LidHardwareObserver {
    private let port: IONotificationPortRef
    private var notification: io_object_t = 0
    private let changed: () -> Void

    init?(_ changed: @escaping () -> Void) {
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return nil }
        self.port = port
        self.changed = changed
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        let status = IOServiceAddInterestNotification(port, service, kIOGeneralInterest, { context, _, _, _ in
            guard let context else { return }
            Unmanaged<LidHardwareObserver>.fromOpaque(context).takeUnretainedValue().changed()
        }, Unmanaged.passUnretained(self).toOpaque(), &notification)
        guard status == KERN_SUCCESS else { return nil }
        IONotificationPortSetDispatchQueue(port, .main)
    }

    deinit {
        if notification != 0 { IOObjectRelease(notification) }
        IONotificationPortDestroy(port)
    }
}

struct PowerProfiles {
    var battery: [String: Int] = [:]
    var ac: [String: Int] = [:]

    init(_ value: String) {
        var section = ""
        for line in value.split(separator: "\n") {
            let fields = line.split(whereSeparator: \.isWhitespace)
            if line.hasSuffix(":") {
                section = String(line)
            } else if fields.count == 2, let value = Int(fields[1]) {
                if section == "Battery Power:" { battery[String(fields[0])] = value }
                if section == "AC Power:" { ac[String(fields[0])] = value }
            }
        }
    }
}

final class PowerModules {
    typealias Runner = (String, [String]) -> (status: Int32, out: String)
    private static let settings = ["lowpowermode", "powernap", "womp", "tcpkeepalive"]
    private static let profileKey = "lidawakeManagedBatterySettings"
    private static let scheduledKey = "lidawakeOwnedWakeTime"
    private static let wakeOwner = "local.lidawake"
    private static let authorizationFile = "/etc/sudoers.d/lidawake-modules"
    private let defaults: UserDefaults
    private let run: Runner
    var report: ((String) -> Void)?
    private var managed: [String: [Int]]
    private var wakeDate: Date? { defaults.object(forKey: Self.scheduledKey) as? Date }
    private var wakeStamp: String? { defaults.string(forKey: "lidawakeOwnedWakeStamp") }

    init(defaults: UserDefaults, run: @escaping Runner) {
        self.defaults = defaults
        self.run = run
        managed = defaults.dictionary(forKey: Self.profileKey) as? [String: [Int]] ?? [:]
    }

    var isAuthorized: Bool { FileManager.default.fileExists(atPath: Self.authorizationFile) }

    static func authorizationRule(for user: String) -> String? {
        guard user.range(of: #"^[A-Za-z0-9_][A-Za-z0-9_.-]*$"#, options: .regularExpression) != nil else { return nil }
        var commands = settings.flatMap { setting in
            ["/usr/bin/pmset -b \(setting) 0", "/usr/bin/pmset -b \(setting) 1"]
        }
        commands += ["/usr/bin/pmset -a autorestart 0", "/usr/bin/pmset -a autorestart 1"]
        let stamp = #"[0-9]{2}/[0-9]{2}/[0-9]{2} [0-9]{2}\:[0-9]{2}\:[0-9]{2}"#
        commands += [
            "/usr/bin/pmset ^schedule wake \(stamp) local[.]lidawake$",
            "/usr/bin/pmset ^schedule cancel wake \(stamp) local[.]lidawake$",
            "/usr/sbin/nvram BootPreference=%01", "/usr/sbin/nvram BootPreference=%00",
            "/usr/sbin/nvram BootPreference=%02",
            "/usr/sbin/nvram -d BootPreference"
        ]
        return user + " ALL=(root) NOPASSWD: " + commands.joined(separator: ", ") + "\n"
    }

    func authorize() -> Bool {
        if isAuthorized { return true }
        guard let rule = Self.authorizationRule(for: NSUserName()) else { return false }
        let dialog = NSAlert()
        dialog.messageText = "Allow Optional Power Controls"
        dialog.informativeText = "LidAwake needs administrator permission for its optional battery settings, one-time wake scheduling, and startup preferences. Only modules you enable will use those controls."
        dialog.addButton(withTitle: "Continue")
        dialog.addButton(withTitle: "Cancel")
        guard dialog.runModal() == .alertFirstButtonReturn else { return false }
        let content = Data(rule.utf8).base64EncodedString()
        let setup = """
        set -eu
        stage=$(/usr/bin/mktemp /private/var/tmp/lidawake-modules.XXXXXX)
        trap '/bin/rm -f "$stage"' EXIT
        /usr/bin/printf %s '\(content)' | /usr/bin/base64 -D > "$stage"
        /usr/sbin/visudo -c -f "$stage"
        /usr/bin/install -o root -g wheel -m 0440 "$stage" '\(Self.authorizationFile)'
        """
        let escaped = setup.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
        var error: NSDictionary?
        NSAppleScript(source: "do shell script \"\(escaped)\" with administrator privileges")?
            .executeAndReturnError(&error)
        if error != nil { report?("macOS power controls could not be authorized.") }
        return error == nil && isAuthorized
    }

    func restoreInterruptedSettings() {
        updateBatterySettings(lowPower: false, suppressWakes: false)
    }

    func updateBatterySettings(lowPower: Bool, suppressWakes: Bool) {
        guard isAuthorized, lowPower || suppressWakes || !managed.isEmpty else { return }
        let output = run("/usr/bin/pmset", ["-g", "custom"])
        guard output.status == 0 else { return }
        let profile = PowerProfiles(output.out).battery
        for key in Self.settings {
            guard let current = profile[key], current == 0 || current == 1 else { continue }
            let target = key == "lowpowermode" ? (lowPower ? 1 : nil) : (suppressWakes ? 0 : nil)
            if let target {
                guard managed[key] == nil, current != target else { continue }
                managed[key] = [current, target]
                saveChanges()
                if !setBatteryValue(key, target) {
                    managed.removeValue(forKey: key)
                    saveChanges()
                    report?("Could not change \(key).")
                }
            } else if let entry = managed[key], entry.count == 2 {
                if current != entry[1] || setBatteryValue(key, entry[0]) {
                    managed.removeValue(forKey: key)
                    saveChanges()
                } else {
                    report?("Could not restore \(key).")
                }
            }
        }
    }

    func scheduleWake(at date: Date, now: Date = Date()) -> Bool {
        guard isAuthorized, date.timeIntervalSince(now) > 60 else { return false }
        if let existing = wakeDate, abs(date.timeIntervalSince(existing)) < 1 { return true }
        guard cancelWake() else { return false }
        let stamp = Self.formatWake(date)
        guard privileged("/usr/bin/pmset", ["schedule", "wake", stamp, Self.wakeOwner]) else {
            report?("Could not schedule the wake.")
            return false
        }
        defaults.set(date, forKey: Self.scheduledKey)
        defaults.set(stamp, forKey: "lidawakeOwnedWakeStamp")
        return true
    }

    @discardableResult
    func cancelWake(now: Date = Date()) -> Bool {
        guard let date = wakeDate else { return true }
        let stamp = wakeStamp ?? Self.formatWake(date)
        if date > now, !privileged("/usr/bin/pmset", ["schedule", "cancel", "wake", stamp, Self.wakeOwner]) {
            report?("Could not cancel LidAwake’s scheduled wake.")
            return false
        }
        defaults.removeObject(forKey: Self.scheduledKey)
        defaults.removeObject(forKey: "lidawakeOwnedWakeStamp")
        return true
    }

    func wakeReached(now: Date) -> Bool {
        guard let date = wakeDate, now.timeIntervalSince(date) >= -5 else { return false }
        defaults.removeObject(forKey: Self.scheduledKey)
        defaults.removeObject(forKey: "lidawakeOwnedWakeStamp")
        return true
    }

    func hasFutureWake(now: Date) -> Bool {
        wakeDate.map { $0 > now } ?? false
    }

    func setBootPreference(_ value: String?) -> Bool {
        guard isAuthorized, #available(macOS 15, *), Self.isAppleSilicon else { return false }
        let key = "lidawakePreviousBootPreference"
        let snapshot = defaults.object(forKey: key) as? String
        let current = currentBootPreference()
        if let value {
            guard ["%00", "%01", "%02"].contains(value), let current else { return false }
            if snapshot == nil { defaults.set(current, forKey: key) }
            if privileged("/usr/sbin/nvram", ["BootPreference=\(value)"]) {
                defaults.set(value, forKey: "lidawakeAppliedBootPreference")
                return true
            }
            if snapshot == nil { defaults.removeObject(forKey: key) }
            return false
        }
        guard let snapshot else { return true }
        guard let current else { return false }
        let applied = defaults.string(forKey: "lidawakeAppliedBootPreference")
        if current == applied {
            let args = snapshot == "" ? ["-d", "BootPreference"] : ["BootPreference=\(snapshot)"]
            guard ["", "%00", "%01", "%02"].contains(snapshot),
                  privileged("/usr/sbin/nvram", args) else { return false }
        }
        defaults.removeObject(forKey: key)
        defaults.removeObject(forKey: "lidawakeAppliedBootPreference")
        return true
    }

    private func currentBootPreference() -> String? {
        let output = run("/usr/sbin/nvram", ["BootPreference"])
        if output.status != 0 {
            return output.out.contains("data was not found") ? "" : nil
        }
        return output.out.split(whereSeparator: \.isWhitespace).last.map(String.init)
    }

    func setRestartAfterPowerLoss(_ enabled: Bool) -> Bool {
        let profile = PowerProfiles(run("/usr/bin/pmset", ["-g", "custom"]).out)
        guard let current = profile.ac["autorestart"] else { return false }
        let key = "lidawakePreviousAutoRestart"
        if enabled {
            guard privileged("/usr/bin/pmset", ["-a", "autorestart", "1"]) else { return false }
            if defaults.object(forKey: key) == nil { defaults.set(current, forKey: key) }
        } else if let previous = defaults.object(forKey: key) as? Int {
            guard current != 1 || privileged("/usr/bin/pmset", ["-a", "autorestart", String(previous)]) else {
                return false
            }
            defaults.removeObject(forKey: key)
        }
        return true
    }

    private static var isAppleSilicon: Bool {
        #if arch(arm64)
        true
        #else
        false
        #endif
    }

    static func formatWake(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "MM/dd/yy HH:mm:ss"
        return formatter.string(from: date)
    }

    private func setBatteryValue(_ key: String, _ value: Int) -> Bool {
        privileged("/usr/bin/pmset", ["-b", key, String(value)])
    }

    private func saveChanges() {
        defaults.set(managed, forKey: Self.profileKey)
    }

    private func privileged(_ path: String, _ args: [String]) -> Bool {
        guard isAuthorized else { return false }
        return run("/usr/bin/sudo", ["-n", path] + args).status == 0
    }
}
