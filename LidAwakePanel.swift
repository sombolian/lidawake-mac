import SwiftUI

enum PanelAction {
    case start(AwakeMode), stop, keepOpen(Int?), stopOpen, sleepTimer(Int?), settings, cleaning
}

final class LidAwakePanelModel: ObservableObject {
    @Published private(set) var snapshot = LidAwakeSnapshot()
    @Published var selectedMode: AwakeMode?

    func update(_ newSnapshot: LidAwakeSnapshot) {
        if snapshot != newSnapshot { snapshot = newSnapshot }
    }
}

extension AwakeMode {
    static let panelModes: [AwakeMode] = [.agents, .jobs, .idle, .indefinite]

    var panelTitle: String {
        switch self {
        case .agents: "Until agents finish"
        case .jobs: "Until jobs finish"
        case .idle: "Until idle"
        case .indefinite: "Until turned off"
        }
    }

    var panelDetail: String {
        switch self {
        case .agents: "Wait for Claude Code, Codex, and tracked work."
        case .jobs: "Wait for downloads, backups, and registered jobs."
        case .idle: "Allow sleep when the closed Mac becomes idle."
        case .indefinite: "Stay awake with the lid closed until you stop the session."
        }
    }

    var panelSymbol: String {
        switch self {
        case .agents: "sparkles"
        case .jobs: "square.stack.3d.up"
        case .idle: "moon"
        case .indefinite: "infinity"
        }
    }
}

struct LidAwakePanel: View {
    enum Page { case home, tools, timer, keepOpen, system }

    @ObservedObject var model: LidAwakePanelModel
    var initialPage: Page = .home
    var perform: (PanelAction) -> Void
    @State private var page: Page?
    @State private var systemBack: Page = .tools
    @State private var customMinutes = ""

    static let width: CGFloat = 340

    private var currentPage: Page { page ?? initialPage }
    private var status: LidAwakeSnapshot { model.snapshot }
    private var selectedMode: AwakeMode { model.selectedMode ?? status.preferredMode }

    var body: some View {
        Group {
            switch currentPage {
            case .home: home
            case .tools: toolPage
            case .timer: timerPage
            case .keepOpen: keepOpenPage
            case .system: systemPage
            }
        }
        .padding(14)
        .frame(width: Self.width)
        .lidSlab()
    }

    // MARK: Home

    private var home: some View {
        VStack(spacing: 14) {
            ZStack(alignment: .top) {
                hero.padding(.top, 4)
                HStack(spacing: 8) {
                    if let battery = status.battery { batteryChip(battery) }
                    Spacer()
                    roundButton("slider.horizontal.3", label: "Tools", help: "Timers, lid-open sessions, and system details") {
                        page = .tools
                    }
                    roundButton("gearshape", label: "Settings", help: "Open LidAwake settings") {
                        perform(.settings)
                    }
                    .keyboardShortcut(",", modifiers: .command)
                }
            }

            if !status.agents.isEmpty { agentBlock }

            actionBar
            if !status.allowsStop {
                Text(selectedMode.panelDetail)
                    .font(.system(size: 11)).foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.top, -4)
            }
        }
    }

    private var hero: some View {
        VStack(spacing: 9) {
            Image(systemName: statusSymbol)
                .font(.system(size: 31, weight: .medium))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(statusTint)
                .frame(height: 40)
                .background {
                    if statusGlows {
                        Circle().fill(statusTint.opacity(0.45)).frame(width: 46, height: 46).blur(radius: 18)
                    }
                }
                .accessibilityHidden(true)
            Text(statusTitle)
                .font(.system(size: 14, weight: .semibold))
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .lidGlass(in: Capsule())
            Text(statusDetail)
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 26)
            if let date = status.timer ?? status.completion {
                countdown(to: date, label: status.timer == nil ? "Sleep in" : "Sleep timer")
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func batteryChip(_ battery: Int) -> some View {
        Button {
            systemBack = .home
            page = .system
        } label: {
            Label("\(battery)%", systemImage: batterySymbol(battery))
                .monospacedDigit()
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(battery <= 20 && !status.pluggedIn ? Color.orange : Color.primary)
                .padding(.horizontal, 11)
                .frame(height: 34)
        }
        .buttonStyle(.lidPill)
        .accessibilityLabel("Battery \(battery) percent\(status.pluggedIn ? ", plugged in" : "")")
        .help("View battery and temperatures")
    }

    private func roundButton(_ symbol: String, label: String, help: String,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) { LidRoundIcon(symbol: symbol) }
            .buttonStyle(.lidRound)
            .accessibilityLabel(label)
            .help(help)
    }

    private var actionBar: some View {
        Group {
            if status.allowsStop {
                Button {
                    perform(status.status == .open ? .stopOpen : .stop)
                } label: {
                    HStack {
                        Text(status.status == .cooling ? "Keep off" : "End session")
                            .font(.system(size: 14, weight: .medium))
                        Spacer()
                        LidRoundIcon(symbol: "stop.fill")
                            .background(Color.primary.opacity(0.13), in: Circle())
                            .accessibilityHidden(true)
                    }
                    .padding(.leading, 18)
                    .padding(.trailing, 6)
                    .frame(height: LidStyle.barHeight)
                }
                .buttonStyle(.lidPill)
            } else {
                HStack(spacing: 8) {
                    modeMenu
                    Spacer(minLength: 0)
                    Button {
                        perform(.start(selectedMode))
                    } label: {
                        LidRoundIcon(symbol: "play.fill", onAccent: true)
                    }
                    .buttonStyle(.lidAccent)
                    .accessibilityLabel("Start session")
                    .help("Start session")
                }
                .padding(.leading, 18)
                .padding(.trailing, 6)
                .frame(height: LidStyle.barHeight)
                .lidGlass(in: Capsule())
            }
        }
    }

    private var modeMenu: some View {
        Menu {
            Picker("Session mode", selection: Binding(
                get: { selectedMode },
                set: { model.selectedMode = $0 }
            )) {
                ForEach(AwakeMode.panelModes, id: \.self) { mode in
                    Label(mode.panelTitle, systemImage: mode.panelSymbol).tag(mode)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 7) {
                Image(systemName: selectedMode.panelSymbol).frame(width: 18)
                Text(selectedMode.panelTitle)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
            }
            .font(.system(size: 14, weight: .medium))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Session mode, \(selectedMode.panelTitle)")
        .help(selectedMode.panelDetail)
    }

    // MARK: Status

    private var statusTitle: String {
        switch status.status {
        case .off: status.autoArmPause?.title ?? "Sleep allowed"
        case .armed: "Staying awake"
        case .open: "Preventing idle sleep"
        case .cooling: "Cooling down"
        case .stoppedForHeat: "Stopped for heat"
        case .ending: "Preparing to sleep"
        }
    }

    private var statusSymbol: String {
        switch status.status {
        case .off: status.autoArmPause == nil ? "moon.zzz.fill" : "pause.circle.fill"
        case .armed, .open: "sun.max.fill"
        case .cooling, .stoppedForHeat: "thermometer.sun.fill"
        case .ending: "moon.stars.fill"
        }
    }

    private var statusTint: Color {
        switch status.status {
        case .armed, .open: Color(red: 1, green: 0.80, blue: 0.28)
        case .cooling, .stoppedForHeat: .orange
        case .off: status.autoArmPause == nil ? .primary : .orange
        case .ending: .primary
        }
    }

    private var statusGlows: Bool {
        switch status.status {
        case .armed, .open, .cooling, .stoppedForHeat: true
        case .off, .ending: false
        }
    }

    private var statusDetail: String {
        switch status.status {
        case .off: status.autoArmPause?.detail ?? "Your Mac can sleep when you close the lid."
        case .armed: status.mode?.panelTitle ?? status.sessionReason ?? "Your Mac can stay awake with the lid closed."
        case .open: status.autoArmPause.map { "\($0.title). \($0.detail)" } ?? "Keep this Mac awake while the lid is open."
        case .cooling: "LidAwake will resume once your Mac cools."
        case .stoppedForHeat: "Start a new session when your Mac is cool."
        case .ending: status.sessionReason ?? "Finishing sleep preparation."
        }
    }

    // MARK: Agents

    private var agentBlock: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(status.agents) { provider in
                HStack(spacing: 8) {
                    Image(systemName: provider.name == "Codex" ? "terminal" : "sparkle")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 16)
                        .accessibilityHidden(true)
                    Text(provider.name).font(.system(size: 13, weight: .medium))
                    Spacer(minLength: 4)
                    Circle().fill(provider.isRunning ? Color.green : Color.secondary.opacity(0.5))
                        .frame(width: 6, height: 6).accessibilityHidden(true)
                    Text(provider.label).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .lidBlock()
    }

    // MARK: Tools

    private var toolPage: some View {
        VStack(spacing: 8) {
            pageTitle("Tools")
            row("Sleep timer", icon: "timer") { page = .timer }
            row("Keep awake with lid open", icon: "display") { page = .keepOpen }
            row("Cleaning lock", icon: "keyboard", detail: "Pause input for one minute.", trailing: nil) {
                perform(.cleaning)
            }
            row("System details", icon: "thermometer.medium") {
                systemBack = .tools
                page = .system
            }
        }
    }

    private var timerPage: some View {
        VStack(spacing: 10) {
            pageTitle("Sleep timer", backTo: .tools)
            if let timer = status.timer { countdown(to: timer, label: "Sleep in") }
            Text("Put this Mac to sleep after a set time.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                ForEach([15, 30, 60], id: \.self) { value in
                    chip(durationLabel(value)) {
                        perform(.sleepTimer(value))
                        page = .home
                    }
                }
            }
            HStack(spacing: 8) {
                TextField("Custom minutes", text: $customMinutes)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .accessibilityLabel("Custom minutes")
                    .onSubmit(startCustomTimer)
                Button(action: startCustomTimer) {
                    LidRoundIcon(symbol: "arrow.up", onAccent: true)
                }
                .buttonStyle(.lidAccent)
                .disabled(customDuration == nil)
                .accessibilityLabel("Start timer")
                .help("Start timer")
            }
            .padding(.leading, 18)
            .padding(.trailing, 6)
            .frame(height: LidStyle.barHeight)
            .lidGlass(in: Capsule())
            if status.timer != nil {
                chip("Cancel timer") { perform(.sleepTimer(nil)); page = .home }
            }
        }
    }

    private var customDuration: Int? {
        guard let value = Int(customMinutes.trimmingCharacters(in: .whitespaces)), (1...1440).contains(value) else { return nil }
        return value
    }

    private func startCustomTimer() {
        guard let customDuration else { return }
        perform(.sleepTimer(customDuration))
        page = .home
    }

    private var keepOpenPage: some View {
        VStack(spacing: 8) {
            pageTitle("Keep awake with lid open", backTo: .tools)
            if let date = status.openUntil {
                if date == .distantFuture {
                    Text("Active until turned off").font(.system(size: 12)).foregroundStyle(.secondary)
                } else {
                    countdown(to: date, label: "Ends in")
                }
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible())], spacing: 8) {
                ForEach([30, 60, 120, 240], id: \.self) { value in
                    chip(durationLabel(value)) {
                        perform(.keepOpen(value))
                        page = .home
                    }
                }
            }
            row("Until turned off", icon: "infinity", trailing: nil) {
                perform(.keepOpen(nil))
                page = .home
            }
            if status.openUntil != nil {
                row("End open-lid session", icon: "stop.circle", trailing: nil) {
                    perform(.stopOpen)
                    page = .home
                }
            }
        }
    }

    private var systemPage: some View {
        VStack(spacing: 12) {
            pageTitle("System details", backTo: systemBack)
            VStack(spacing: 9) {
                if let battery = status.battery { metric("Battery", "\(battery)%\(status.pluggedIn ? ", plugged in" : "")") }
                if let budget = status.batteryBudget, let used = status.batteryUsed {
                    metric("Battery budget", "\(used) of \(budget) percentage points used")
                }
                metric("Thermal state", status.thermalState)
                if let cpu = status.cpuTemperature { metric("CPU temperature", "\(cpu)°C") }
                if let battery = status.batteryTemperature { metric("Battery temperature", "\(battery)°C") }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .lidBlock()
            if let notice = status.notice {
                Text(notice).font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 6)
            }
        }
    }

    // MARK: Pieces

    private func metric(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value).fontWeight(.medium).monospacedDigit()
        }
        .font(.system(size: 12.5))
        .accessibilityElement(children: .combine)
    }

    private func countdown(to date: Date, label: String) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let remaining = max(0, Int(ceil(date.timeIntervalSince(context.date))))
            let formatted = remaining >= 3600
                ? String(format: "%d:%02d:%02d", remaining / 3600, (remaining / 60) % 60, remaining % 60)
                : String(format: "%d:%02d", remaining / 60, remaining % 60)
            Label("\(label) \(formatted)", systemImage: "timer")
                .monospacedDigit().font(.system(size: 12, weight: .semibold))
        }
    }

    private func pageTitle(_ title: String, backTo: Page = .home) -> some View {
        ZStack {
            Text(title).font(.system(size: 14, weight: .semibold))
            HStack {
                Button {
                    page = backTo
                } label: {
                    LidRoundIcon(symbol: "chevron.left")
                }
                .buttonStyle(.lidRound)
                .accessibilityLabel("Back")
                Spacer()
            }
        }
        .padding(.bottom, 2)
    }

    /// A full-width glass row.
    private func row(_ title: String, icon: String, detail: String? = nil, trailing: String? = "chevron.right",
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 11) {
                Image(systemName: icon).font(.system(size: 13, weight: .medium)).frame(width: 20)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13, weight: .medium))
                    if let detail {
                        Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 1)
                if let trailing {
                    Image(systemName: trailing).font(.system(size: 10, weight: .bold)).foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: detail == nil ? LidStyle.rowHeight : LidStyle.rowHeight + 8)
        }
        .buttonStyle(.lidPill)
    }

    /// A short glass button that shares its row equally.
    private func chip(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 13, weight: .medium))
                .frame(maxWidth: .infinity, minHeight: LidStyle.rowHeight - 4)
        }
        .buttonStyle(.lidPill)
    }

    private func durationLabel(_ minutes: Int) -> String {
        minutes == 60 ? "1 hour" : (minutes >= 120 ? "\(minutes / 60) hours" : "\(minutes) min")
    }

    private func batterySymbol(_ percentage: Int) -> String {
        if status.pluggedIn { return "battery.100percent.bolt" }
        if percentage <= 20 { return "battery.25percent" }
        if percentage <= 50 { return "battery.50percent" }
        if percentage <= 75 { return "battery.75percent" }
        return "battery.100percent"
    }
}
