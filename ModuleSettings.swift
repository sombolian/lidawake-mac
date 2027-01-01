import AppKit
import SwiftUI
import ServiceManagement
import UniformTypeIdentifiers

private enum SettingsCategory: String, CaseIterable, Identifiable {
    case general = "General"
    case agents = "Agents"
    case power = "Power"
    case sessions = "Sessions"
    case devices = "Devices"
    case automation = "Automation"

    var id: Self { self }

    var icon: String {
        switch self {
        case .general: "gearshape"
        case .agents: "sparkles"
        case .power: "battery.100percent.bolt"
        case .sessions: "timer"
        case .devices: "display"
        case .automation: "point.3.connected.trianglepath.dotted"
        }
    }

    var detail: String {
        switch self {
        case .general: "Startup, display behavior, and heat protection."
        case .agents: "Keep your Mac awake while Codex or Claude Code is running."
        case .power: "Choose how LidAwake behaves on battery and AC power."
        case .sessions: "Set defaults for idle sleep, tracked jobs, and timers."
        case .devices: "Control sound, input, privacy, and removable drives."
        case .automation: "Start sessions from your network, schedule, apps, and devices."
        }
    }
}

private enum SettingKind { case toggle, text, number, volume, thermalLimit, sessionMode, action, note }

private struct SettingRow: Identifiable {
    let key: String
    let title: String
    let kind: SettingKind
    let detail: String?
    let visibleWhenEnabled: String?

    var id: String { key }
    var actionTitle: String {
        switch key {
        case "previewSound": "Preview"
        case "agentScreenCheck": "Check"
        case "cleaningLock": "Lock input"
        case "wifiAccess": "Allow…"
        case "importRule": "Import…"
        default: "Choose…"
        }
    }

    init(_ key: String, _ title: String, _ kind: SettingKind = .toggle,
         detail: String? = nil, when visibleWhenEnabled: String? = nil) {
        self.key = key
        self.title = title
        self.kind = kind
        self.detail = detail
        self.visibleWhenEnabled = visibleWhenEnabled
    }
}

private struct SettingsGroup: Identifiable {
    let title: String
    let rows: [SettingRow]
    var id: String { title }

    init(_ title: String, _ rows: [SettingRow]) {
        self.title = title
        self.rows = rows
    }

    static func forCategory(_ category: SettingsCategory) -> [Self] {
        switch category {
        case .general:
            [
                .init("Startup and display", [
                    .init("openAtLogin", "Open at login"),
                    .init("keepScreenOn", "Keep display on while awake",
                          detail: "Prevents display sleep during awake sessions. The lid lock setting takes priority.")
                ]),
                .init("Lid controls", [
                    .init("preferredMode", "Preferred session mode", .sessionMode,
                          detail: "Used by Option-close and the quick menu."),
                    .init("optionClose", "Hold Option when closing the lid",
                          detail: "Start a session that ends when the lid reopens.")
                ]),
                .init("Heat protection", [
                    .init("heatProtection", "Pause when the Mac gets too hot"),
                    .init("cutoffPercent", "CPU temperature limit", .thermalLimit,
                          detail: "The battery limit remains 45°C.", when: "heatProtection")
                ])
            ]
        case .agents:
            [
                .init("Session behavior", [
                    .init("agentStatus", "Show open agents in the menu bar panel"),
                    .init("armWhileAgents", "Arm automatically during agent work",
                          detail: "Pauses at \(AwakePolicy.defaultLowBatteryLimit)% battery or less. Plug in to resume."),
                    .init("ignoreHistoricalUnknown", "Ignore old incomplete sessions",
                          detail: "Applies when you start a session to wait for work to finish."),
                    .init("sleepUntilReset", "Sleep until usage limits reset",
                          detail: "Requires AC power and a reset time reported by the agent."),
                    .init("resumeCodexAtReset", "Ask Codex to continue after wake", when: "sleepUntilReset")
                ]),
                .init("Agent screen", [
                    .init("agentScreen", "Provide a display for agents",
                          detail: "Use a second display or create a temporary virtual display."),
                    .init("agentScreenCheck", "Check screen capture", .action)
                ]),
                .init("Status light shortcuts", [
                    .init("agentLightActiveShortcut", "Running", .text),
                    .init("agentLightFinishedShortcut", "Not running", .text)
                ])
            ]
        case .power:
            [
                .init("Battery", [
                    .init("batteryBudgetEnabled", "Limit battery use during a session"),
                    .init("batteryBudget", "Budget in percentage points", .number, when: "batteryBudgetEnabled"),
                    .init("lowPowerClosed", "Use Low Power Mode while closed"),
                    .init("sleepMeansSleep", "Reduce automatic wakes on battery"),
                    .init("bagCheck", "Report unexpected closed-lid wakefulness")
                ]),
                .init("Connected to power", [
                    .init("armWhilePluggedIn", "Arm while connected to power"),
                    .init("homeServer", "Home Server",
                          detail: "Arm at login and keep the Mac awake with the lid closed."),
                    .init("restartAfterPowerLoss", "Restart automatically after power loss")
                ]),
                .init("Startup", [
                    .init("stayOffOnOpen", "Stay powered off when opening the lid"),
                    .init("stayOffOnPower", "Stay powered off when connecting to power")
                ]),
                .init("Cooling", [
                    .init("fanCapability", "Fan Boost", .note, detail: "Unavailable in this build.")
                ])
            ]
        case .sessions:
            [
                .init("Idle detection", [
                    .init("idleMinutes", "Minutes before idle sleep", .number,
                          detail: "Applies to sessions set to Until idle.")
                ]),
                .init("Sleep timer", [
                    .init("fadeSleepAudio", "Fade audio before the timer ends")
                ])
            ]
        case .devices:
            [
                .init("Sound", [
                    .init("closeSound", "Play a sound when the lid closes"),
                    .init("closeSoundVolume", "Lid-close volume", .volume, when: "closeSound"),
                    .init("previewSound", "Preview sound", .action),
                    .init("quietClose", "Mute audio while the lid is closed")
                ]),
                .init("Keyboard", [
                    .init("capsLockControl", "Use Caps Lock to arm LidAwake"),
                    .init("cleaningLock", "Lock input for cleaning", .action)
                ]),
                .init("Privacy", [
                    .init("passwordAfterClose", "Lock macOS on lid action",
                          detail: "Switch off Agent Screen to use this lock."),
                    .init("passwordLockOnReopen", "Lock when reopening the lid",
                          detail: "Switch off to lock when closing the lid.", when: "passwordAfterClose")
                ]),
                .init("Connected devices", [
                    .init("bluetoothOffWhileClosed", "Turn Bluetooth off before closed-lid sleep"),
                    .init("ejectOnSleep", "Eject selected volumes before sleep"),
                    .init("chooseEjectVolumes", "Choose volumes to eject", .action, when: "ejectOnSleep")
                ])
            ]
        case .automation:
            [
                .init("Remote connections", [
                    .init("connectedSSH", "Stay awake for incoming SSH connections"),
                    .init("connectedScreenSharing", "Stay awake for incoming Screen Sharing"),
                    .init("connectedGraceSeconds", "Seconds to wait after disconnecting", .number)
                ]),
                .init("Apps and Wi-Fi", [
                    .init("armAppBundleID", "App bundle identifier", .text),
                    .init("chooseApp", "Choose an application", .action),
                    .init("armAppClosedOnly", "Apply the app rule only with the lid closed"),
                    .init("armWiFiSSID", "Wi-Fi network name", .text),
                    .init("armWiFiACOnly", "Apply the Wi-Fi rule only on AC power"),
                    .init("wifiAccess", "Allow Wi-Fi detection", .action)
                ]),
                .init("Schedule", [
                    .init("armScheduleEnabled", "Arm on a schedule"),
                    .init("armScheduleStart", "Start time (24-hour)", .text, when: "armScheduleEnabled"),
                    .init("armScheduleEnd", "End time (24-hour)", .text, when: "armScheduleEnabled"),
                    .init("armScheduleDays", "Choose weekdays", .action, when: "armScheduleEnabled")
                ]),
                .init("Connected drive", [
                    .init("armDriveUUID", "Volume UUID", .text),
                    .init("chooseArmDrive", "Choose a mounted volume", .action)
                ]),
                .init("Shortcuts", [
                    .init("lidCloseShortcut", "Run on lid close", .text),
                    .init("lidOpenShortcut", "Run on lid open", .text)
                ]),
                .init("Custom rules", [
                    .init("importRule", "Import a rule", .action),
                    .init("customAutomationEnabled", "Enable imported rule")
                ])
            ]
        }
    }
}

final class ModuleSettings: ObservableObject {
    private weak var app: AppDelegate?
    private let defaults: UserDefaults
    private let sessions: LidSessions
    private var controller: NSWindowController?

    init(app: AppDelegate) {
        self.app = app
        defaults = app.defaults
        sessions = app.sessions
    }

    func show() {
        if controller == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 745, height: 585),
                                  styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
            window.title = "LidAwake Settings"
            // The whole window is one glass slab, drawn by SettingsView, so the title bar gets out of the way.
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            window.isOpaque = false
            window.backgroundColor = .clear
            window.minSize = NSSize(width: 600, height: 460)
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(rootView: SettingsView(settings: self))
            window.setContentSize(NSSize(width: 745, height: 585))
            window.center()
            controller = NSWindowController(window: window)
        }
        objectWillChange.send()
        controller?.showWindow(nil)
        controller?.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    fileprivate func isOn(_ key: String) -> Bool {
        switch key {
        case "openAtLogin": SMAppService.mainApp.status == .enabled
        case "keepScreenOn": app?.keepScreenOn == true
        case "heatProtection": app?.heatProtection == true
        default: defaults.bool(forKey: key)
        }
    }

    fileprivate func available(_ key: String) -> Bool {
        switch key {
        case "bluetoothOffWhileClosed": DeviceModules.bluetoothControlAvailable
        case "customAutomationEnabled": defaults.data(forKey: "customAutomationRule") != nil
        default: true
        }
    }

    fileprivate func changeToggle(_ key: String, to value: Bool) {
        guard value != isOn(key) else { return }
        defer { objectWillChange.send() }
        switch key {
        case "openAtLogin":
            app?.toggleLogin()
        case "keepScreenOn":
            app?.toggleScreen()
        case "heatProtection":
            app?.toggleProtection()
        default:
            guard sessions.allowSetting(key, value: value) else { return }
            defaults.set(value, forKey: key)
            if key == "customAutomationEnabled", value,
               let data = defaults.data(forKey: "customAutomationRule"),
               (try? CustomAutomationRule.parse(data).needsWiFi) == true {
                DispatchQueue.main.async { AutomationMonitor.requestWiFiAccess() }
            }
            sessions.settingsChanged()
        }
    }

    fileprivate func value(for key: String) -> String {
        defaults.string(forKey: key) ?? (key == "connectedGraceSeconds" ? "60" : "")
    }

    fileprivate func save(_ input: String, row: SettingRow) -> String {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let old = value(for: row.key)
        guard text != old else { return old }
        if row.kind == .number {
            guard let number = Int(text) else { return old }
            let range: ClosedRange<Int>
            switch row.key {
            case "batteryBudget": range = 1...80
            case "idleMinutes": range = 1...240
            default: range = 0...3600
            }
            guard range.contains(number) else { return old }
            defaults.set(number, forKey: row.key)
        } else {
            defaults.set(text, forKey: row.key)
            if row.key == "armWiFiSSID", !text.isEmpty {
                DispatchQueue.main.async { AutomationMonitor.requestWiFiAccess() }
            }
        }
        objectWillChange.send()
        sessions.settingsChanged()
        return value(for: row.key)
    }

    fileprivate var closeVolume: Double { defaults.double(forKey: "closeSoundVolume") }
    fileprivate func setCloseVolume(_ volume: Double) {
        defaults.set(volume, forKey: "closeSoundVolume")
        objectWillChange.send()
    }

    fileprivate var heatLimit: Int { app?.limitPercent ?? recommendedPercent }
    fileprivate func setHeatLimit(_ limit: Int) {
        app?.setHeatLimit(limit)
        objectWillChange.send()
    }

    fileprivate var preferredMode: AwakeMode { sessions.preferredMode }
    fileprivate func setPreferredMode(_ mode: AwakeMode) {
        defaults.set(mode == .agents, forKey: "finishAgents")
        defaults.set(mode == .jobs, forKey: "finishJobs")
        defaults.set(mode == .idle, forKey: "sleepWhenIdle")
        app?.resetPanelMode()
        objectWillChange.send()
        sessions.settingsChanged()
    }

    fileprivate func command(_ key: String) {
        switch key {
        case "previewSound": sessions.previewSound()
        case "cleaningLock": sessions.cleaningLock()
        case "agentScreenCheck": sessions.checkAgentScreen()
        case "wifiAccess": DispatchQueue.main.async { AutomationMonitor.requestWiFiAccess() }
        case "chooseApp": chooseApp()
        case "chooseArmDrive": chooseVolumes(eject: false)
        case "chooseEjectVolumes": chooseVolumes(eject: true)
        case "armScheduleDays": chooseWeekdays()
        case "importRule": importRule()
        default: break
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
        objectWillChange.send()
        sessions.settingsChanged()
    }

    private func showMessage(_ title: String, _ body: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = body
        alert.runModal()
    }
}

private struct SettingsView: View {
    @ObservedObject var settings: ModuleSettings
    @State private var selection = SettingsCategory.general

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(selection.rawValue).font(.system(size: 24, weight: .semibold))
                        Text(selection.detail).font(.system(size: 12.5)).foregroundStyle(.secondary)
                    }
                    .padding(.leading, 16)
                    ForEach(SettingsGroup.forCategory(selection)) { group in
                        groupView(group)
                    }
                }
                .padding(.leading, 8)
                .padding(.trailing, 20)
                .padding(.top, 4)
                .padding(.bottom, 22)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(selection)
        }
        .frame(minWidth: 600, minHeight: 460)
        .background { Color.clear.lidSlab(cornerRadius: 0).ignoresSafeArea() }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(SettingsCategory.allCases) { category in
                let selected = selection == category
                Button {
                    selection = category
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: category.icon).font(.system(size: 13, weight: .medium)).frame(width: 20)
                        Text(category.rawValue).font(.system(size: 13, weight: selected ? .semibold : .medium))
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(selected ? Color.primary : Color.secondary)
                    .padding(.horizontal, 14)
                    .frame(height: 36)
                }
                .buttonStyle(SidebarPillStyle(selected: selected))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer(minLength: 12)
            if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                Text("LidAwake \(version)")
                    .foregroundStyle(.tertiary)
                    .font(.system(size: 11))
                    .padding(.leading, 14)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 14)
        .frame(width: 184)
    }

    @ViewBuilder private func groupView(_ group: SettingsGroup) -> some View {
        let rows = group.rows.filter { row in row.visibleWhenEnabled.map(settings.isOn) ?? true }
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
                Text(group.title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
                    .padding(.leading, 16)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { row in
                        settingView(row)
                        if row.id != rows.last?.id {
                            Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1).padding(.horizontal, 16)
                        }
                    }
                }
                .lidBlock()
            }
        }
    }

    private func settingView(_ row: SettingRow) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title).font(.system(size: 13, weight: .medium))
                if let detail = row.detail {
                    Text(detail).font(.system(size: 11.5)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 6)
            control(row)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 44)
        .padding(.vertical, row.detail == nil ? 0 : 6)
    }

    @ViewBuilder private func control(_ row: SettingRow) -> some View {
        switch row.kind {
        case .toggle:
            Toggle(row.title, isOn: Binding(
                get: { settings.isOn(row.key) },
                set: { settings.changeToggle(row.key, to: $0) }
            ))
            .toggleStyle(.switch)
            .labelsHidden()
            .disabled(!settings.available(row.key))
        case .text, .number:
            SettingEntry(settings: settings, row: row, saved: settings.value(for: row.key))
                .frame(width: row.kind == .number ? 72 : 178)
        case .volume:
            HStack(spacing: 8) {
                Slider(value: Binding(get: { settings.closeVolume }, set: settings.setCloseVolume), in: 0...1)
                    .frame(width: 120)
                    .accessibilityLabel(row.title)
                Text("\(Int(settings.closeVolume * 100))%").font(.system(size: 11.5))
                    .monospacedDigit().foregroundStyle(.secondary)
                    .frame(width: 34, alignment: .trailing)
            }
        case .thermalLimit:
            Picker(row.title, selection: Binding(get: { settings.heatLimit }, set: settings.setHeatLimit)) {
                ForEach(cutoffLevels, id: \.percent) { level in
                    Text("\(level.name) (\(Int(normalCPU * Double(level.percent) / 100))°C)").tag(level.percent)
                }
            }
            .labelsHidden()
            .lidSystemGlass()
            .fixedSize()
        case .sessionMode:
            Picker(row.title, selection: Binding(get: { settings.preferredMode }, set: settings.setPreferredMode)) {
                ForEach(AwakeMode.panelModes, id: \.self) { mode in
                    Text(mode.panelTitle).tag(mode)
                }
            }
            .labelsHidden()
            .lidSystemGlass()
            .fixedSize()
        case .action:
            Button(row.actionTitle) { settings.command(row.key) }
                .lidSystemGlass()
                .accessibilityLabel(row.title)
        case .note:
            EmptyView()
        }
    }
}

/// A sidebar row: a glass pill when selected, bare text otherwise.
private struct SidebarPillStyle: ButtonStyle {
    var selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration, selected: selected)
    }

    private struct Row: View {
        let configuration: Configuration
        let selected: Bool
        @State private var hovering = false

        var body: some View {
            Group {
                if selected {
                    configuration.label.lidGlass(in: Capsule())
                } else {
                    configuration.label
                        .background(Color.primary.opacity(hovering ? 0.07 : 0), in: Capsule())
                }
            }
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
            .onHover { hovering = $0 }
        }
    }
}

private struct SettingEntry: View {
    var settings: ModuleSettings
    var row: SettingRow
    var saved: String
    @FocusState private var focused: Bool
    @State private var draft: String?

    var body: some View {
        TextField(row.kind == .number ? "" : "None", text: Binding(
            get: { draft ?? saved },
            set: { draft = $0 }
        ))
        .textFieldStyle(.plain)
        .font(.system(size: 13))
        .multilineTextAlignment(row.kind == .number ? .trailing : .leading)
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(Color.primary.opacity(focused ? 0.13 : 0.07), in: Capsule())
        .accessibilityLabel(row.title)
        .focused($focused)
        .onSubmit(commit)
        .onChange(of: focused) { _, value in if !value { commit() } }
        .onDisappear { commit() }
    }

    private func commit() {
        guard let draft else { return }
        self.draft = nil
        _ = settings.save(draft, row: row)
    }
}
