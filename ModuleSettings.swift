import AppKit
import UniformTypeIdentifiers

final class ModuleSettings: NSObject, NSTextFieldDelegate {
    private enum Kind { case toggle, text, number, command }
    private struct Row {
        let key: String
        let title: String
        let kind: Kind
        var hint: String = ""
        init(_ key: String, _ title: String, _ kind: Kind = .toggle, _ hint: String = "") {
            self.key = key
            self.title = title
            self.kind = kind
            self.hint = hint
        }
    }

    private let defaults: UserDefaults
    private let sessions: LidSessions
    private var controller: NSWindowController?
    private let sections: [(String, [Row])] = [
        ("Agents", [
            .init("agentStatus", "Show agent status in the menu bar"),
            .init("agentNotifications", "Notify me when agents finish or need input"),
            .init("finishAgents", "Sleep after agent work finishes", .toggle,
                  "Applies when you arm LidAwake. Unknown work keeps the session awake."),
            .init("ignoreHistoricalUnknown", "Ignore old unknown states when I arm a session", .toggle,
                  "Enable only when old runs are no longer doing work. New activity is still tracked."),
            .init("armWhileAgents", "Arm automatically while agents work"),
            .init("sleepUntilReset", "Sleep until the usage limit resets", .toggle,
                  "Schedules a wake while plugged in when the provider reports a reset time."),
            .init("resumeCodexAtReset", "Ask Codex to continue after a scheduled wake", .toggle,
                  "Uses the installed Codex CLI and a running local Codex server."),
            .init("agentScreen", "Keep a display awake for agents", .toggle,
                  "Creates a temporary virtual display if a second display is unavailable."),
            .init("agentScreenCheck", "Check Agent Screen", .command),
            .init("agentLightActiveShortcut", "Shortcut while agents work", .text),
            .init("agentLightWaitingShortcut", "Shortcut when agents need input", .text),
            .init("agentLightFinishedShortcut", "Shortcut when agents finish", .text),
            .init("agentLightFailedShortcut", "Shortcut when an agent fails", .text)
        ]),
        ("Power", [
            .init("optionClose", "Hold Option while closing the lid to arm"),
            .init("armWhilePluggedIn", "Arm while connected to power"),
            .init("homeServer", "Home Server", .toggle, "Arms at login and keeps the Mac awake with the lid closed."),
            .init("restartAfterPowerLoss", "Restart automatically after power loss"),
            .init("batteryBudgetEnabled", "End a session at its battery budget"),
            .init("batteryBudget", "Battery budget in percentage points", .number),
            .init("lowPowerClosed", "Use Low Power Mode while closed on battery"),
            .init("sleepMeansSleep", "Suppress supported automatic wake sources on battery"),
            .init("stayOffOnOpen", "Stay powered off when opening the lid"),
            .init("stayOffOnPower", "Stay powered off when connecting to power"),
            .init("bluetoothOffWhileClosed", "Turn Bluetooth off before closed-lid sleep"),
            .init("fanCapability", "Fan Boost", .command),
            .init("bagCheck", "Report when the closed Mac stayed awake unexpectedly")
        ]),
        ("Sessions", [
            .init("finishJobs", "Sleep after downloads, backups, and registered jobs finish"),
            .init("sleepWhenIdle", "Sleep when the closed Mac is idle"),
            .init("idleMinutes", "Minutes before idle sleep", .number),
            .init("fadeSleepAudio", "Fade audio before a sleep timer ends"),
            .init("keepAwake", "Keep Awake and Sleep Timer", .command,
                  "Timed controls are available from the LidAwake menu.")
        ]),
        ("Devices", [
            .init("capsLockControl", "Use Caps Lock to arm and indicate an awake session"),
            .init("closeSound", "Play a sound after an armed lid close"),
            .init("closeSoundVolume", "Lid-close sound volume from 0 to 1", .number),
            .init("previewSound", "Preview Sound", .command),
            .init("quietClose", "Mute audio while the lid is closed"),
            .init("cleaningLock", "Lock Input for Cleaning", .command),
            .init("passwordAfterClose", "Lock macOS on the selected lid action"),
            .init("passwordLockOnReopen", "Lock on reopen", .toggle,
                  "Leaving this off locks on close. Switch off Agent Screen to use this lock."),
            .init("ejectOnSleep", "Eject selected volumes before sleep"),
            .init("chooseEjectVolumes", "Choose Volumes to Eject…", .command)
        ]),
        ("Automation", [
            .init("connectedSSH", "Stay awake during inbound SSH sessions"),
            .init("connectedScreenSharing", "Stay awake during inbound screen sharing"),
            .init("connectedGraceSeconds", "Seconds to wait after a remote session ends", .number),
            .init("armAppBundleID", "Arm while this app's bundle identifier is running", .text),
            .init("chooseApp", "Choose an Application…", .command),
            .init("armAppClosedOnly", "Apply the app rule only with the lid closed"),
            .init("armWiFiSSID", "Arm on this Wi-Fi network", .text),
            .init("armWiFiACOnly", "Apply the Wi-Fi rule only while plugged in"),
            .init("wifiAccess", "Allow Wi-Fi Network Detection", .command),
            .init("armScheduleEnabled", "Arm on a daily schedule"),
            .init("armScheduleStart", "Schedule starts at HH:mm", .text),
            .init("armScheduleEnd", "Schedule ends at HH:mm", .text),
            .init("armScheduleDays", "Schedule weekdays", .command),
            .init("armDriveUUID", "Arm while this volume UUID is mounted", .text),
            .init("chooseArmDrive", "Choose a Mounted Volume…", .command),
            .init("lidCloseShortcut", "Shortcut to run on lid close", .text),
            .init("lidOpenShortcut", "Shortcut to run on lid open", .text),
            .init("importRule", "Import Custom Rule…", .command),
            .init("customAutomationEnabled", "Enable imported custom rule")
        ])
    ]

    init(defaults: UserDefaults, sessions: LidSessions) {
        self.defaults = defaults
        self.sessions = sessions
        super.init()
    }

    func show() {
        if controller == nil { createWindow() }
        controller?.showWindow(nil)
        controller?.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func createWindow(selected: Int = 0) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 655, height: 540),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.title = "LidAwake Settings"
        window.minSize = NSSize(width: 505, height: 350)
        window.isReleasedWhenClosed = false
        let tabs = NSTabView(frame: window.contentView?.bounds.insetBy(dx: 14, dy: 12) ?? .zero)
        tabs.autoresizingMask = [.width, .height]
        for (title, rows) in sections {
            let tab = NSTabViewItem(identifier: title)
            tab.label = title
            tab.view = content(for: rows)
            tabs.addTabViewItem(tab)
        }
        tabs.selectTabViewItem(at: selected)
        window.contentView?.addSubview(tabs)
        window.center()
        controller = NSWindowController(window: window)
    }

    private func content(for rows: [Row]) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 12, bottom: 14, right: 12)
        let document = SettingsDocumentView()
        scroll.documentView = document
        stack.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        for row in rows {
            let view = control(for: row)
            stack.addArrangedSubview(view)
            if !row.hint.isEmpty {
                let hint = NSTextField(wrappingLabelWithString: row.hint)
                hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
                hint.textColor = .secondaryLabelColor
                hint.preferredMaxLayoutWidth = 450
                stack.addArrangedSubview(hint)
            }
        }
        let width = max(480, scroll.contentSize.width)
        document.frame.size = NSSize(width: width, height: stack.fittingSize.height)
        document.autoresizingMask = [.width]
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            stack.topAnchor.constraint(equalTo: document.topAnchor)
        ])
        document.frame.size.height = stack.fittingSize.height
        return scroll
    }

    private func control(for row: Row) -> NSView {
        switch row.kind {
        case .toggle:
            let box = NSButton(checkboxWithTitle: row.title, target: self, action: #selector(changeToggle(_:)))
            box.identifier = NSUserInterfaceItemIdentifier(row.key)
            box.state = defaults.bool(forKey: row.key) ? .on : .off
            if row.key == "bluetoothOffWhileClosed" {
                box.isEnabled = DeviceModules.bluetoothControlAvailable
            }
            return box
        case .text, .number:
            let label = NSTextField(labelWithString: row.title)
            let field = NSTextField(string: defaults.string(forKey: row.key) ?? initialValue(for: row.key))
            field.identifier = NSUserInterfaceItemIdentifier(row.key)
            field.delegate = self
            field.setAccessibilityLabel(row.title)
            field.widthAnchor.constraint(equalToConstant: row.kind == .text ? 170 : 70).isActive = true
            let line = NSStackView(views: [label, field])
            line.orientation = .horizontal
            line.spacing = 10
            return line
        case .command:
            let button = NSButton(title: row.title, target: self, action: #selector(command(_:)))
            button.identifier = NSUserInterfaceItemIdentifier(row.key)
            return button
        }
    }

    @objc private func changeToggle(_ sender: NSButton) {
        guard let key = sender.identifier?.rawValue else { return }
        let value = sender.state == .on
        if sessions.allowSetting(key, value: value) {
            defaults.set(value, forKey: key)
            if key == "customAutomationEnabled", value,
               let data = defaults.data(forKey: "customAutomationRule"),
               (try? CustomAutomationRule.parse(data).needsWiFi) == true {
                DispatchQueue.main.async { AutomationMonitor.requestWiFiAccess() }
            }
            sessions.settingsChanged()
        } else {
            sender.state = defaults.bool(forKey: key) ? .on : .off
        }
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField, let key = field.identifier?.rawValue,
              let row = sections.flatMap(\.1).first(where: { $0.key == key }) else { return }
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if row.kind == .number {
            guard let number = Double(text), number.isFinite,
                  (key == "closeSoundVolume" ? (0...1).contains(number) : (1...3600).contains(number) && number.rounded() == number)
            else {
                field.stringValue = defaults.string(forKey: key) ?? initialValue(for: key)
                return
            }
            defaults.set(number, forKey: key)
        } else {
            defaults.set(text, forKey: key)
            if key == "armWiFiSSID", !text.isEmpty {
                DispatchQueue.main.async { AutomationMonitor.requestWiFiAccess() }
            }
        }
        sessions.settingsChanged()
    }

    private func initialValue(for key: String) -> String {
        key == "connectedGraceSeconds" ? "60" : ""
    }

    @objc private func command(_ sender: NSButton) {
        switch sender.identifier?.rawValue {
        case "previewSound": sessions.previewSound()
        case "cleaningLock": sessions.cleaningLock()
        case "agentScreenCheck": sessions.checkAgentScreen()
        case "wifiAccess": DispatchQueue.main.async { AutomationMonitor.requestWiFiAccess() }
        case "chooseApp": chooseApp()
        case "chooseArmDrive": chooseVolumes(eject: false)
        case "chooseEjectVolumes": chooseVolumes(eject: true)
        case "armScheduleDays": chooseWeekdays()
        case "importRule": importRule()
        case "fanCapability":
            showMessage("Fan Boost is unavailable", "This build has no verified fan control on this Mac.")
        case "keepAwake":
            showMessage("Timed sessions", "Right-click the LidAwake menu bar icon to start Keep Awake or a sleep timer.")
        default:
            break
        }
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.message = "Choose the app that should keep your Mac awake."
        guard panel.runModal() == .OK, let url = panel.url,
              let identifier = Bundle(url: url)?.bundleIdentifier else { return }
        defaults.set(identifier, forKey: "armAppBundleID")
        reloadAutomation()
    }

    private func chooseVolumes(eject: Bool) {
        if eject {
            let options = DeviceModules.removableVolumes()
            guard !options.isEmpty else {
                showMessage("No removable volumes", "Connect a removable drive to select it.")
                return
            }
            let selected = Set(defaults.stringArray(forKey: "ejectVolumeUUIDs") ?? [])
            if let choices = chooseMany(title: "Volumes to eject before sleep",
                                        names: options.map(\.name),
                                        checked: options.map { selected.contains($0.id) }) {
                let shown = Set(options.map(\.id))
                let keep = selected.subtracting(shown)
                defaults.set(Array(keep.union(choices.map { options[$0].id })).sorted(),
                             forKey: "ejectVolumeUUIDs")
                sessions.settingsChanged()
            }
        } else {
            let volumes = AutomationMonitor.mountedVolumes()
            guard !volumes.isEmpty else { return }
            let alert = NSAlert()
            alert.messageText = "Volume to arm LidAwake"
            let choices = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 260, height: 26))
            choices.addItems(withTitles: volumes.map(\.name))
            alert.accessoryView = choices
            alert.addButton(withTitle: "Choose")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() == .alertFirstButtonReturn, volumes.indices.contains(choices.indexOfSelectedItem) {
                defaults.set(volumes[choices.indexOfSelectedItem].uuid, forKey: "armDriveUUID")
                reloadAutomation()
            }
        }
    }

    private func chooseWeekdays() {
        let days = defaults.array(forKey: "armScheduleDays") as? [Int] ?? Array(1...7)
        if let chosen = chooseMany(title: "Days the schedule starts",
                                   names: Calendar.current.weekdaySymbols,
                                   checked: (1...7).map(days.contains)) {
            defaults.set(chosen.map { $0 + 1 }, forKey: "armScheduleDays")
            sessions.settingsChanged()
        }
    }

    private func chooseMany(title: String, names: [String], checked: [Bool]) -> [Int]? {
        let alert = NSAlert()
        alert.messageText = title
        let buttons = zip(names, checked).map { name, enabled in
            let button = NSButton(checkboxWithTitle: name, target: nil, action: nil)
            button.state = enabled ? .on : .off
            return button
        }
        let stack = NSStackView(views: buttons)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.frame.size = stack.fittingSize
        alert.accessoryView = stack
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
            ? buttons.indices.filter { buttons[$0].state == .on } : nil
    }

    private func importRule() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= 32_768 else {
                showMessage("Custom rule is too large", "Choose a rule JSON file under 32 KB.")
                return
            }
            let data = try Data(contentsOf: url)
            let rule = try CustomAutomationRule.parse(data)
            let preview = NSAlert()
            preview.messageText = rule.displayName
            preview.informativeText = rule.summary
            preview.addButton(withTitle: "Import Rule")
            preview.addButton(withTitle: "Cancel")
            guard preview.runModal() == .alertFirstButtonReturn else { return }
            defaults.set(data, forKey: "customAutomationRule")
            defaults.set(false, forKey: "customAutomationEnabled")
            reloadAutomation()
        } catch {
            showMessage("Could not import the rule", error.localizedDescription)
        }
    }

    private func reloadAutomation() {
        controller?.close()
        createWindow(selected: 4)
        show()
        sessions.settingsChanged()
    }

    private func showMessage(_ title: String, _ body: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = body
        alert.runModal()
    }
}

private final class SettingsDocumentView: NSView {
    override var isFlipped: Bool { true }
}
