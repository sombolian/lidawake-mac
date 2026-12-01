import Foundation

@main
struct DeviceModulesTests {
    static func main() {
        let suite = "local.lidawake.device-tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set("Good Night", forKey: "lidCloseShortcut")
        defaults.set("Good Morning", forKey: "lidOpenShortcut")
        defaults.set("Lamp Red", forKey: "agentLightWaitingShortcut")
        defaults.set("Lamp Green", forKey: "agentLightFinishedShortcut")
        var shortcuts: [String] = []
        let modules = DeviceModules(defaults: defaults, runShortcut: { shortcuts.append($0) })
        modules.update(closed: false, armed: false)
        modules.lidChanged(closed: false, armed: false)
        modules.lidChanged(closed: true, armed: true)
        modules.lidChanged(closed: true, armed: true)
        modules.update(closed: true, armed: true)
        modules.lidChanged(closed: false, armed: false)
        require(shortcuts == ["Good Night", "Good Morning"], "Only physical lid transitions may run shortcuts")

        modules.setAgentLight("waiting")
        modules.setAgentLight("waiting")
        modules.setAgentLight("finished")
        modules.setAgentLight("unknown")
        require(shortcuts == ["Good Night", "Good Morning", "Lamp Red", "Lamp Green"],
                "Agent Light must run each chosen status shortcut once and ignore unconfigured statuses")

        let output = DeviceAudioControl(uid: "speaker", kind: .volume, element: 0)
        var audio: [DeviceAudioControl: Double] = [output: 0.8]
        let read: (DeviceAudioControl) -> Double? = { audio[$0] }
        let write: (DeviceAudioControl, Double) -> Bool = { audio[$0] = $1; return true }
        let ownership = DeviceAudioOwnership(defaults: defaults)
        ownership.apply(.fade, to: [output], read: read, write: write) { $0 * 0.5 }
        require(audio[output] == 0.4, "The fade must apply to the captured volume")
        ownership.apply(.fade, to: [output], read: read, write: write) { $0 * 0.25 }
        require(audio[output] == 0.2, "Fade must derive subsequent values from the original volume")
        let recovered = DeviceAudioOwnership(defaults: defaults)
        recovered.restore(.fade, read: read, write: write)
        require(audio[output] == 0.8, "Audio settings left by an interrupted process must be recoverable")
        recovered.apply(.fade, to: [output], read: read, write: write) { $0 * 0.5 }
        audio[output] = 0.55
        recovered.apply(.fade, to: [output], read: read, write: write) { $0 * 0.25 }
        recovered.restore(.fade, read: read, write: write)
        require(audio[output] == 0.55, "The app must neither override nor restore over a manual adjustment")

        let headphones = DeviceAudioControl(uid: "headphones", kind: .volume, element: 0)
        audio[headphones] = 0.6
        recovered.apply(.fade, to: [output], read: read, write: write) { $0 * 0.5 }
        recovered.apply(.fade, to: [headphones], read: read, write: write) { $0 * 0.5 }
        require(audio[output] == 0.55 && audio[headphones] == 0.3,
                "Changing output must restore the prior route and fade the replacement route")
        recovered.restore(.fade, read: read, write: write)
        require(audio[headphones] == 0.6, "Fade cancellation must restore the replacement route")

        let mute = DeviceAudioControl(uid: "speaker", kind: .mute, element: 0)
        audio[mute] = 1
        recovered.apply(.quiet, to: [mute], read: read, write: write) { _ in 1 }
        audio[mute] = 0
        recovered.apply(.quiet, to: [mute], read: read, write: write) { _ in 1 }
        require(audio[mute] == 0, "Quiet Close must yield to a manual unmute on an already-muted route")
        recovered.restore(.quiet, read: read, write: write)
        require(audio[mute] == 0, "A user may unmute a route that was already muted before Quiet Close")

        require(modules.prepareForSleep(), "Unconfigured ejection must never block sleep")
        modules.cleanup()

        var radioOn = true
        var radioWrites: [Bool] = []
        let radio = DeviceBluetoothOwnership(defaults: defaults, read: { radioOn }, write: { radioWrites.append($0) })
        let now = Date()
        require(radio.prepare(now: now) == .waiting && radioWrites == [false],
                "Sleep preparation must wait for confirmation that Bluetooth is off")
        radioOn = false
        require(radio.prepare(now: now.addingTimeInterval(1)) == .ready,
                "Bluetooth confirmation must allow sleep preparation to proceed")
        let recoveredRadio = DeviceBluetoothOwnership(defaults: defaults, read: { radioOn }, write: { radioWrites.append($0); radioOn = $0 })
        recoveredRadio.restore()
        require(radioOn && radioWrites == [false, true], "Restart must restore Bluetooth after an app-owned change")
        radioOn = false
        let disabledRadio = DeviceBluetoothOwnership(defaults: defaults, read: { radioOn }, write: { radioWrites.append($0) })
        require(disabledRadio.prepare(now: now) == .ready, "Bluetooth already off must allow sleep without a write")
        disabledRadio.restore()
        require(!radioOn && radioWrites == [false, true], "Bluetooth must remain off if the app did not change it")
        print("Device module tests passed")
    }

    private static func require(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() { fatalError(message) }
    }
}
