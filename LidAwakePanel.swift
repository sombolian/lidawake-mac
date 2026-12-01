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
    enum Page { case home, modes, activity, tools, timer, keepOpen, system }

    @ObservedObject var model: LidAwakePanelModel
    var icon: NSImage?
    var initialPage: Page = .home
    var perform: (PanelAction) -> Void
    @Environment(\.colorScheme) private var colorScheme
    @State private var page: Page?
    @State private var systemBack: Page = .tools
    @State private var customMinutes = ""

    static let width: CGFloat = 352

    private var currentPage: Page { page ?? initialPage }
    private var status: LidAwakeSnapshot { model.snapshot }
    private var selectedMode: AwakeMode { model.selectedMode ?? status.preferredMode }
    private var accent: Color { Color(red: 0.31, green: 0.23, blue: 0.78) }
    private var ink: Color {
        colorScheme == .dark ? Color(red: 0.76, green: 0.72, blue: 1) : accent
    }

    var body: some View {
        Group {
            switch currentPage {
            case .home: home
            case .modes: modePage
            case .activity: activityPage
            case .tools: toolPage
            case .timer: timerPage
            case .keepOpen: keepOpenPage
            case .system: systemPage
            }
        }
        .padding(16)
        .frame(width: Self.width)
        .background(Color(nsColor: .windowBackgroundColor))
        .tint(accent)
    }

    private var home: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 7) {
                if let icon {
                    Image(nsImage: icon).resizable().frame(width: 29, height: 29).accessibilityHidden(true)
                } else {
                    Image(systemName: "laptopcomputer").foregroundStyle(ink).frame(width: 29, height: 29)
                }
                Text("LidAwake").font(.system(size: 16, weight: .semibold))
                Spacer()
                Button {
                    perform(.settings)
                } label: {
                    Image(systemName: "gearshape").font(.system(size: 15, weight: .medium))
                        .frame(width: 29, height: 29)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Settings")
                .help("Open LidAwake settings")
                .keyboardShortcut(",", modifiers: .command)
            }

            sessionCard

            if let activity = status.activity {
                agentOverview(activity)
            } else if status.loadingAgents {
                Label("Checking agent activity…", systemImage: "sparkles")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }

            Divider()
            HStack {
                Button {
                    page = .tools
                } label: {
                    Label("Tools", systemImage: "slider.horizontal.3").font(.system(size: 12, weight: .medium))
                        .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
                Spacer()
                if let battery = status.battery {
                    Button {
                        systemBack = .home
                        page = .system
                    } label: {
                        Label("\(battery)%", systemImage: batterySymbol(battery))
                            .monospacedDigit()
                            .font(.system(size: 12, weight: .medium))
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(battery <= 20 && !status.pluggedIn ? Color.orange : Color.secondary)
                    .accessibilityLabel("Battery \(battery) percent\(status.pluggedIn ? ", plugged in" : "")")
                    .help("View battery and temperatures")
                }
            }
        }
    }

    private var sessionCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .center, spacing: 11) {
                Image(systemName: statusSymbol)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(statusInk)
                    .frame(width: 39, height: 39)
                    .background(statusInk.opacity(colorScheme == .dark ? 0.15 : 0.10), in: RoundedRectangle(cornerRadius: 11))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(statusTitle).font(.system(size: 18, weight: .semibold))
                    Text(statusDetail).font(.system(size: 12)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }

            if let date = status.timer ?? status.completion {
                countdown(to: date, label: status.timer == nil ? "Sleep in" : "Sleep timer")
            }

            if !status.allowsStop {
                Button {
                    page = .modes
                } label: {
                    HStack {
                        Label(selectedMode.panelTitle, systemImage: selectedMode.panelSymbol)
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color(nsColor: .controlBackgroundColor).opacity(0.65), in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Session mode, \(selectedMode.panelTitle)")
            }

            if status.allowsStop {
                Button {
                    perform(status.status == .open ? .stopOpen : .stop)
                } label: {
                    Text(status.status == .cooling ? "Keep off" : "End session")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .tint(ink)
            } else {
                Button {
                    perform(.start(selectedMode))
                } label: {
                    Text("Start session").frame(maxWidth: .infinity).fontWeight(.semibold)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        }
        .padding(12)
        .background {
            RoundedRectangle(cornerRadius: 13).fill(statusInk.opacity(colorScheme == .dark ? 0.065 : 0.055))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 13).strokeBorder(statusInk.opacity(colorScheme == .dark ? 0.20 : 0.16))
                .allowsHitTesting(false)
        }
    }

    private var statusTitle: String {
        switch status.status {
        case .off: "Sleep allowed"
        case .armed: "Staying awake"
        case .open: "Preventing idle sleep"
        case .cooling: "Cooling down"
        case .stoppedForHeat: "Stopped for heat"
        case .ending: "Preparing to sleep"
        }
    }

    private var statusSymbol: String {
        switch status.status {
        case .off: "moon.zzz.fill"
        case .armed, .open: "sun.max.fill"
        case .cooling, .stoppedForHeat: "thermometer.sun.fill"
        case .ending: "moon.stars.fill"
        }
    }

    private var statusInk: Color {
        switch status.status {
        case .cooling, .stoppedForHeat: .orange
        default: ink
        }
    }

    private var statusDetail: String {
        switch status.status {
        case .off: "Your Mac can sleep when you close the lid."
        case .armed: status.mode?.panelTitle ?? status.sessionReason ?? "Your Mac can stay awake with the lid closed."
        case .open: "Keep this Mac awake while the lid is open."
        case .cooling: "LidAwake will resume once your Mac cools."
        case .stoppedForHeat: "Start a new session when your Mac is cool."
        case .ending: status.sessionReason ?? "Finishing sleep preparation."
        }
    }

    private func agentOverview(_ activity: PanelActivity) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Agents").font(.system(size: 13, weight: .semibold))
                Spacer()
                if !activity.providers.isEmpty || !activity.reliable {
                    Button("Activity") { page = .activity }
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(ink)
                }
            }
            if activity.providers.isEmpty {
                Text(activity.reliable ? "No recent work" : "Activity unavailable")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .padding(.vertical, 3)
            } else {
                ForEach(activity.providers.prefix(3)) { provider in
                    HStack(spacing: 7) {
                        Image(systemName: provider.name == "Codex" ? "terminal" : "sparkle")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 17)
                            .accessibilityHidden(true)
                        Text(provider.name).font(.system(size: 12, weight: .medium))
                        Spacer(minLength: 4)
                        providerIndicator(provider)
                    }
                    .frame(minHeight: 22)
                    .accessibilityElement(children: .combine)
                }
                if !activity.reliable {
                    Text("Some activity is unavailable").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func providerIndicator(_ provider: AgentProviderStatus) -> some View {
        let live = [
            (provider.waiting, "need input", Color.orange),
            (provider.running, "running", ink),
            (provider.limited, "limited", Color.orange),
            (provider.unknown, "unknown", Color.secondary),
            (provider.failed, "failed", Color.red)
        ].filter { $0.0 > 0 }
        let shown = live.prefix(2)
        return HStack(spacing: 5) {
            if live.isEmpty {
                Text("Idle").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            } else {
                ForEach(shown, id: \.1) { count, label, color in
                    Text("\(count) \(label)")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(color)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(color.opacity(0.11), in: Capsule())
                }
                if live.count > shown.count {
                    let additional = live.dropFirst(shown.count).reduce(0) { $0 + $1.0 }
                    Text("+\(additional)").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                        .accessibilityLabel("\(additional) other statuses")
                }
            }
        }
    }

    private var modePage: some View {
        VStack(alignment: .leading, spacing: 6) {
            pageTitle("Session mode")
            ForEach(AwakeMode.panelModes, id: \.self) { mode in
                row(mode.panelTitle, icon: mode.panelSymbol, detail: mode.panelDetail,
                    trailing: selectedMode == mode ? "checkmark" : nil) {
                    model.selectedMode = mode
                    page = .home
                }
                if mode != .indefinite { Divider() }
            }
        }
    }

    private var activityPage: some View {
        VStack(alignment: .leading, spacing: 10) {
            pageTitle("Agent activity")
            if let activity = status.activity {
                if activity.ongoing.isEmpty && activity.recent.isEmpty {
                    Text(activity.reliable ? "No recent work" : "Activity unavailable")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            activityGroup("In progress", runs: activity.ongoing)
                            activityGroup("Recent", runs: activity.recent)
                        }.padding(.trailing, 10)
                    }
                    .frame(height: min(265, CGFloat(activity.ongoing.count + activity.recent.count) * 26 + 55))
                }
                if !activity.reliable {
                    Text("Some activity is unavailable").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private func activityGroup(_ title: String, runs: [AgentRun]) -> some View {
        if !runs.isEmpty {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            ForEach(runs, id: \.id) { run in
                let label = runState(run.state)
                HStack(spacing: 6) {
                    Circle().fill(label.1).frame(width: 6, height: 6).accessibilityHidden(true)
                    Text(run.provider).fontWeight(.medium)
                    Spacer(minLength: 4)
                    Text(label.0).foregroundStyle(.secondary)
                    Text(run.updatedAt, style: .time).foregroundStyle(.secondary).monospacedDigit()
                }
                .font(.system(size: 11))
                .frame(minHeight: 18)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func runState(_ state: AgentRunState) -> (String, Color) {
        switch state {
        case .running: ("Running", ink)
        case .waiting: ("Needs input", .orange)
        case .rateLimited: ("Rate limited", .orange)
        case .unknown: ("Unknown", .secondary)
        case .failed: ("Failed", .red)
        case .finished: ("Finished", .green)
        }
    }

    private var toolPage: some View {
        VStack(alignment: .leading, spacing: 5) {
            pageTitle("Tools")
            row("Sleep timer", icon: "timer") { page = .timer }
            Divider()
            row("Keep awake with lid open", icon: "display") { page = .keepOpen }
            Divider()
            row("Cleaning lock", icon: "keyboard", detail: "Pause input for one minute.", trailing: nil) {
                perform(.cleaning)
            }
            Divider()
            row("System details", icon: "thermometer.medium") {
                systemBack = .tools
                page = .system
            }
        }
    }

    private var timerPage: some View {
        VStack(alignment: .leading, spacing: 10) {
            pageTitle("Sleep timer", backTo: .tools)
            if let timer = status.timer { countdown(to: timer, label: "Sleep in") }
            Text("Put this Mac to sleep after a set time.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
            HStack(spacing: 7) {
                ForEach([15, 30, 60], id: \.self) { value in
                    Button(durationLabel(value)) {
                        perform(.sleepTimer(value))
                        page = .home
                    }.frame(maxWidth: .infinity)
                }
            }.controlSize(.large)
            HStack(spacing: 8) {
                TextField("Custom minutes", text: $customMinutes)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Custom minutes")
                    .onSubmit(startCustomTimer)
                Button("Start", action: startCustomTimer).disabled(customDuration == nil)
            }
            if status.timer != nil {
                Button("Cancel timer") { perform(.sleepTimer(nil)); page = .home }
                    .buttonStyle(.plain).foregroundStyle(ink).font(.system(size: 12, weight: .medium))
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
        VStack(alignment: .leading, spacing: 6) {
            pageTitle("Keep awake with lid open", backTo: .tools)
            if let date = status.openUntil {
                if date == .distantFuture {
                    Text("Active until turned off").font(.system(size: 12)).foregroundStyle(.secondary)
                } else {
                    countdown(to: date, label: "Ends in")
                }
            }
            ForEach([30, 60, 120, 240, 0], id: \.self) { value in
                row(value == 0 ? "Until turned off" : durationLabel(value), icon: value == 0 ? "infinity" : "clock", trailing: nil) {
                    perform(.keepOpen(value == 0 ? nil : value))
                    page = .home
                }
            }
            if status.openUntil != nil {
                Divider()
                row("End open-lid session", icon: "stop.circle", trailing: nil) {
                    perform(.stopOpen)
                    page = .home
                }
            }
        }
    }

    private var systemPage: some View {
        VStack(alignment: .leading, spacing: 9) {
            pageTitle("System details", backTo: systemBack)
            if let battery = status.battery { metric("Battery", "\(battery)%\(status.pluggedIn ? ", plugged in" : "")") }
            if let budget = status.batteryBudget, let used = status.batteryUsed {
                metric("Battery budget", "\(used) of \(budget) percentage points used")
            }
            metric("Thermal state", status.thermalState)
            if let cpu = status.cpuTemperature { metric("CPU temperature", "\(cpu)°C") }
            if let battery = status.batteryTemperature { metric("Battery temperature", "\(battery)°C") }
            if let notice = status.notice {
                Divider()
                Text(notice).font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func metric(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value).fontWeight(.medium).monospacedDigit()
        }
        .font(.system(size: 12))
        .accessibilityElement(children: .combine)
    }

    private func countdown(to date: Date, label: String) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let remaining = max(0, Int(ceil(date.timeIntervalSince(context.date))))
            let formatted = remaining >= 3600
                ? String(format: "%d:%02d:%02d", remaining / 3600, (remaining / 60) % 60, remaining % 60)
                : String(format: "%d:%02d", remaining / 60, remaining % 60)
            Label("\(label) \(formatted)", systemImage: "timer")
                .monospacedDigit().font(.system(size: 12, weight: .semibold)).foregroundStyle(ink)
        }
    }

    private func pageTitle(_ title: String, backTo: Page = .home) -> some View {
        HStack(spacing: 9) {
            Button {
                page = backTo
            } label: {
                Image(systemName: "chevron.left").font(.system(size: 13, weight: .semibold))
                    .frame(width: 26, height: 26)
                    .background(Color.secondary.opacity(0.11), in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Back")
            Text(title).font(.system(size: 15, weight: .semibold))
            Spacer(minLength: 0)
        }
        .padding(.bottom, 5)
    }

    private func row(_ title: String, icon: String, detail: String? = nil, trailing: String? = "chevron.right",
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 9) {
                Image(systemName: icon).foregroundStyle(ink).frame(width: 21)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).fontWeight(.medium)
                    if let detail {
                        Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 1)
                if let trailing {
                    Image(systemName: trailing).font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(trailing == "checkmark" ? ink : Color.secondary)
                }
            }
            .font(.system(size: 12))
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
