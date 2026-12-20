import Foundation

extension AgentActivity {
    func disabledReason(autoArm: Bool, showAgents: Bool) -> AutoArmPause? {
        showAgents && isRunning && !autoArm ? .disabled : nil
    }
}

extension AutoArmPause {
    var title: String { self == .disabled ? "Auto-arm off" : "Auto-arm paused" }

    var detail: String {
        switch self {
        case .disabled: "Turn on automatic arming in Settings → Agents."
        case .lowBattery(let limit): "Battery at \(limit)% or less. Plug in to resume."
        case .manualStop: "Session ended manually. Start a session to resume."
        case .externalChange: "Sleep settings changed outside LidAwake. Start a session to resume."
        case .batteryBudget: "Battery budget reached. Start a new session to resume."
        case .timer: "Sleep timer ended the session. Start a new session to resume."
        case .heat: "Your Mac is too hot. Let it cool down."
        case .permission: "Start a session to allow LidAwake to control sleep."
        case .systemDenied: "macOS couldn’t change the sleep setting. Start a session to retry."
        }
    }
}

struct LidAwakeSnapshot: Equatable {
    enum Status: Equatable { case off, armed, open, cooling, stoppedForHeat, ending }

    var status: Status = .off
    var preferredMode: AwakeMode = .indefinite
    var mode: AwakeMode?
    var sessionReason: String?
    var timer: Date?
    var completion: Date?
    var openUntil: Date?
    var battery: Int?
    var pluggedIn = false
    var batteryUsed: Int?
    var batteryBudget: Int?
    var thermalState = "Normal"
    var cpuTemperature: Int?
    var batteryTemperature: Int?
    var notice: String?
    var autoArmPause: AutoArmPause?
    var agents: [AgentProviderStatus] = []

    var allowsStop: Bool {
        switch status {
        case .armed, .open, .cooling, .ending: return true
        case .off, .stoppedForHeat: return false
        }
    }
}
