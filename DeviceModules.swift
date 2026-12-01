import AppKit
import ApplicationServices
import CoreAudio
import DiskArbitration
import IOKit
import IOKit.hidsystem
import ScreenCaptureKit

final class DeviceModules {
    struct Volume {
        let id: String
        let name: String
        fileprivate let url: URL
    }

    let defaults: UserDefaults
    var report: ((String) -> Void)?
    var sleepPreparationChanged: (() -> Void)?
    var capsLockRequested: ((Bool) -> Void)?

    private let shortcutQueue = DispatchQueue(label: "local.lidawake.shortcuts", qos: .utility)
    private let overrideRunShortcut: ((String) -> Void)?
    private let audio: DeviceAudioOwnership
    private let bluetooth: DeviceBluetoothOwnership
    private let cleaningLock = CleaningLock()
    private let capsLock: CapsLockSwitch
    private var lastLidEvent: Bool?
    private var currentLidClosed = false
    private var pendingCloseSound = false
    private var sound: NSSound?
    private var previewSound: NSSound?
    private var quietAfter: TimeInterval = 0
    private var lastLight: String?
    private var unsupportedQuiet = false
    private var unsupportedFade = false
    private var fade: Double?
    private var ejection: EjectionRequest?
    private var lastEjectionFailure: Date?
    private var bluetoothReported = false
    private var bluetoothPollScheduled = false
    private var capsLockReported = false
    private var quietFollowUp: DispatchWorkItem?

    init(defaults: UserDefaults, runShortcut: ((String) -> Void)? = nil) {
        self.defaults = defaults
        overrideRunShortcut = runShortcut
        audio = DeviceAudioOwnership(defaults: defaults)
        bluetooth = DeviceBluetoothOwnership(defaults: defaults, read: BluetoothController.read, write: BluetoothController.write)
        capsLock = CapsLockSwitch(defaults: defaults)
        restoreAudio(.quiet)
        restoreAudio(.fade)
        bluetooth.restore()
        capsLock.restore()
        capsLock.onChange = { [weak self] armed in self?.capsLockRequested?(armed) }
        cleaningLock.onInterruption = { [weak self] in
            self?.report?("Cleaning Lock ended because macOS paused input filtering.")
        }
    }

    func lidChanged(closed: Bool, armed: Bool) {
        guard lastLidEvent != closed else { return }
        lastLidEvent = closed
        pendingCloseSound = closed
        if !closed {
            sound?.stop()
            quietAfter = 0
            cancelSleepPreparation()
        }
        cleaningLock.stop()
        update(closed: closed, armed: armed)
        if defaults.bool(forKey: "passwordAfterClose"), closed != defaults.bool(forKey: "passwordLockOnReopen") {
            lockSession()
        }
        runShortcut(defaults.string(forKey: closed ? "lidCloseShortcut" : "lidOpenShortcut"))
    }

    func update(closed: Bool, armed: Bool) {
        currentLidClosed = closed
        if lastLidEvent == nil { lastLidEvent = closed }
        if !closed { pendingCloseSound = false }
        updateCapsLock(armed: armed)
        if !closed || !defaults.bool(forKey: "bluetoothOffWhileClosed") { bluetooth.restore() }
        if closed && armed && pendingCloseSound {
            pendingCloseSound = false
            if defaults.bool(forKey: "closeSound") {
                sound = playCloseSound()
                if let sound {
                    quietAfter = ProcessInfo.processInfo.systemUptime + sound.duration
                    let followUp = DispatchWorkItem { [weak self] in
                        guard let self, self.lastLidEvent == true, self.quietFollowUp?.isCancelled == false else { return }
                        self.update(closed: true, armed: true)
                    }
                    quietFollowUp = followUp
                    DispatchQueue.main.asyncAfter(deadline: .now() + sound.duration, execute: followUp)
                }
            }
        }

        if closed && armed && defaults.bool(forKey: "quietClose") {
            // A policy refresh can precede delivery of the lid event that queues the confirmation sound.
            if lastLidEvent == true && ProcessInfo.processInfo.systemUptime >= quietAfter {
                let mute = DeviceAudioHardware.controls(.mute)
                if mute.isEmpty { restoreAudio(.fade) }
                let controls = mute.isEmpty ? DeviceAudioHardware.controls(.volume) : mute
                let applied = audio.apply(.quiet, to: controls, read: DeviceAudioHardware.read, write: DeviceAudioHardware.write) {
                    _ in mute.isEmpty ? 0 : 1
                }
                reportUnsupportedAudio(!applied, quiet: true)
            }
        } else {
            quietFollowUp?.cancel()
            restoreAudio(.quiet)
            unsupportedQuiet = false
        }
        updateFade()
    }

    func setFade(progress: Double?) {
        fade = progress.flatMap { $0.isFinite ? max(0, min(1, $0)) : nil }
        updateFade()
    }

    func wake() {
        cleaningLock.stop()
        cancelSleepPreparation()
        setFade(progress: nil)
    }

    func cleanup() {
        cleaningLock.stop()
        capsLock.stop()
        cancelSleepPreparation()
        quietFollowUp?.cancel()
        sound?.stop()
        previewSound?.stop()
        restoreAudio(.quiet)
        setFade(progress: nil)
    }

    func previewCloseSound() {
        previewSound?.stop()
        previewSound = playCloseSound()
    }

    func setAgentLight(_ state: String) {
        let key: String?
        switch state.lowercased() {
        case "active", "running": key = "agentLightActiveShortcut"
        case "waiting", "waiting for the user", "waitingforuser", "approval", "needsinput", "ratelimited", "rate-limited":
            key = "agentLightWaitingShortcut"
        case "finished", "completed": key = "agentLightFinishedShortcut"
        case "failed", "error": key = "agentLightFailedShortcut"
        default: key = nil
        }
        let shortcut = key.flatMap { defaults.string(forKey: $0) }
        let fingerprint = key.flatMap { key in shortcut.map { key + "\n" + $0 } }
        guard fingerprint != lastLight else { return }
        lastLight = fingerprint
        runShortcut(shortcut)
    }

    func startCleaningLock() -> Bool {
        guard AXIsProcessTrusted() else {
            requestAccessibility()
            report?("Allow Accessibility access in System Settings to use Cleaning Lock.")
            return false
        }
        guard CGPreflightListenEventAccess() else {
            _ = CGRequestListenEventAccess()
            report?("Allow Input Monitoring in System Settings so Escape can release Cleaning Lock.")
            return false
        }
        guard cleaningLock.start() else {
            report?("macOS could not start input filtering for Cleaning Lock.")
            return false
        }
        return true
    }

    func requestAccessibility() {
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
    }

    static var capsLockAvailable: Bool { CapsLockSwitch.read() != nil }
    static var bluetoothControlAvailable: Bool { BluetoothController.read() != nil }
    static var agentScreenAvailable: Bool { !agentDisplayIDs().isEmpty }

    func requestCapsLockAccess() { _ = CGRequestListenEventAccess() }
    func requestAgentScreenAccess() { _ = CGRequestScreenCaptureAccess() }

    func verifyAgentScreen() {
        let candidates = Set(Self.agentDisplayIDs())
        guard !candidates.isEmpty else {
            report?("Agent Screen needs an active external or virtual display.")
            return
        }
        guard CGPreflightScreenCaptureAccess() else {
            requestAgentScreenAccess()
            report?("Allow Screen & System Audio Recording in System Settings to verify Agent Screen capture.")
            return
        }
        SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: true) { [weak self] content, error in
            guard let display = content?.displays.first(where: { candidates.contains($0.displayID) }) else {
                self?.reportOnMain("Agent Screen could not find a shareable display\(error.map { ": \($0.localizedDescription)" } ?? ".")")
                return
            }
            let config = SCStreamConfiguration()
            config.width = 64
            config.height = 64
            config.showsCursor = false
            let filter = SCContentFilter(display: display, excludingWindows: [])
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { [weak self] image, error in
                if let image, image.width > 0, image.height > 0 {
                    self?.reportOnMain("Agent Screen capture succeeded on the active external or virtual display.")
                } else {
                    self?.reportOnMain("Agent Screen capture failed\(error.map { ": \($0.localizedDescription)" } ?? ".")")
                }
            }
        }
    }

    private static func agentDisplayIDs() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).filter { id in
            CGDisplayIsBuiltin(id) == 0 && CGDisplayIsAsleep(id) == 0 && !CGDisplayBounds(id).isEmpty
        }
    }

    private func reportOnMain(_ message: String) {
        DispatchQueue.main.async { [weak self] in self?.report?(message) }
    }

    private func updateCapsLock(armed: Bool) {
        guard defaults.bool(forKey: "capsLockControl") else {
            capsLock.stop()
            capsLockReported = false
            return
        }
        guard capsLock.synchronize(armed: armed) else {
            if !capsLockReported { report?("Caps Lock needs Input Monitoring permission and a compatible keyboard.") }
            capsLockReported = true
            return
        }
        capsLockReported = false
    }

    static func removableVolumes() -> [Volume] {
        let keys: Set<URLResourceKey> = [.volumeUUIDStringKey, .volumeNameKey, .volumeIsLocalKey,
                                         .volumeIsEjectableKey, .volumeIsRemovableKey, .volumeIsInternalKey]
        return (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys), options: []) ?? [])
            .compactMap { url in
                guard url.path != "/", let values = try? url.resourceValues(forKeys: keys),
                      values.volumeIsLocal == true, values.volumeIsInternal == false,
                      values.volumeIsEjectable == true || values.volumeIsRemovable == true,
                      let id = values.volumeUUIDString else { return nil }
                return Volume(id: id, name: values.volumeName ?? url.lastPathComponent, url: url)
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func prepareForSleep() -> Bool {
        guard prepareEjection() else { return false }
        guard currentLidClosed, defaults.bool(forKey: "bluetoothOffWhileClosed") else { return true }
        switch bluetooth.prepare(now: Date()) {
        case .ready: return true
        case .waiting:
            if !bluetoothPollScheduled {
                bluetoothPollScheduled = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    guard let self else { return }
                    self.bluetoothPollScheduled = false
                    self.sleepPreparationChanged?()
                }
            }
            return false
        case .failed:
            if !bluetoothReported { report?("Bluetooth Off While Closed could not confirm that Bluetooth turned off.") }
            bluetoothReported = true
            return true
        }
    }

    func cancelSleepPreparation() {
        ejection?.cancel()
        bluetooth.restore()
        bluetoothReported = false
    }

    private func prepareEjection() -> Bool {
        guard defaults.bool(forKey: "ejectOnSleep") else { return true }
        let selected = Set(defaults.stringArray(forKey: "ejectVolumeUUIDs") ?? [])
        guard !selected.isEmpty else { return true }
        if ejection != nil { return false }
        let volumes = Self.removableVolumes().filter { selected.contains($0.id) }
        guard !volumes.isEmpty else { return true }
        if let lastEjectionFailure, Date().timeIntervalSince(lastEjectionFailure) < 15 { return false }
        let request = EjectionRequest()
        ejection = request
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var failures: [String] = []
            for volume in volumes {
                if request.isCancelled { break }
                guard Self.removableVolumes().contains(where: { $0.id == volume.id && $0.url == volume.url }) else { continue }
                do {
                    try Self.ejectVolume(volume)
                } catch {
                    failures.append("\(volume.name): \(error.localizedDescription)")
                }
            }
            let failure = failures.isEmpty ? nil : "Cannot eject " + failures.joined(separator: "\n")
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.ejection = nil
                self.lastEjectionFailure = failure == nil ? nil : Date()
                if let failure {
                    self.report?(failure)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in self?.sleepPreparationChanged?() }
                }
                self.sleepPreparationChanged?()
            }
        }
        return false
    }

    private static func ejectVolume(_ volume: Volume) throws {
        if let session = DASessionCreate(kCFAllocatorDefault),
           let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, volume.url as CFURL),
           let whole = DADiskCopyWholeDisk(disk), CFEqual(disk, whole) {
            try NSWorkspace.shared.unmountAndEjectDevice(at: volume.url)
            return
        }
        // Ejecting a partition's host disk could remove other volumes. Unmount the selected partition normally.
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        task.arguments = ["unmount", volume.url.path]
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try task.run()
        task.waitUntilExit()
        if task.terminationStatus != 0 {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "macOS could not unmount the volume. It may be busy."])
        }
    }

    private func updateFade() {
        guard let fade else {
            restoreAudio(.fade)
            unsupportedFade = false
            return
        }
        let available = DeviceAudioHardware.controls(.volume)
        let controls = available.filter { !audio.manages($0, reason: .quiet) }
        if controls.isEmpty && !available.isEmpty { return }
        let applied = audio.apply(.fade, to: controls, read: DeviceAudioHardware.read, write: DeviceAudioHardware.write) {
            $0 * (1 - fade)
        }
        reportUnsupportedAudio(!applied, quiet: false)
    }

    private func restoreAudio(_ reason: DeviceAudioOwnership.Reason) {
        audio.restore(reason, read: DeviceAudioHardware.read, write: DeviceAudioHardware.write)
    }

    private func reportUnsupportedAudio(_ unsupported: Bool, quiet: Bool) {
        if quiet {
            if unsupported && !unsupportedQuiet { report?("Quiet Close cannot control the current audio output.") }
            unsupportedQuiet = unsupported
        } else {
            if unsupported && !unsupportedFade { report?("Sleep Timer cannot fade the current audio output.") }
            unsupportedFade = unsupported
        }
    }

    private func playCloseSound() -> NSSound? {
        let preferred = defaults.object(forKey: "closeSoundVolume") == nil ? 0.5 : defaults.double(forKey: "closeSoundVolume")
        guard preferred.isFinite, preferred > 0 else { return nil }
        guard let sound = NSSound(data: Self.confirmationSound) else { return nil }
        sound.volume = Float(min(1, preferred))
        guard sound.play() else {
            report?("Lid-Close Sound could not play on the current audio output.")
            return nil
        }
        return sound
    }

    private static let confirmationSound: Data = {
        let sampleRate: UInt32 = 22_050
        let samples = Int(Double(sampleRate) * 0.28)
        let byteCount = UInt32(samples * 2)
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8)
        append(36 + byteCount)
        data.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(sampleRate)
        append(sampleRate * 2)
        append(UInt16(2))
        append(UInt16(16))
        data.append(contentsOf: "data".utf8)
        append(byteCount)
        for i in 0..<samples {
            let time = Double(i) / Double(sampleRate)
            let noteStart = time < 0.12 ? 0.0 : 0.12
            let frequency = time < 0.12 ? 659.25 : 880.0
            let noteTime = time - noteStart
            let noteDuration = time < 0.12 ? 0.12 : 0.16
            let envelope = max(0, min(noteTime / 0.012, (noteDuration - noteTime) / 0.045, 1))
            append(Int16(sin(noteTime * frequency * 2 * .pi) * envelope * 10_000))
        }
        return data
    }()

    private func runShortcut(_ selection: String?) {
        guard let selection, !selection.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if let overrideRunShortcut {
            overrideRunShortcut(selection)
            return
        }
        shortcutQueue.async { [weak self] in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
            process.arguments = ["run", "--", selection]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            let errorMessage: String
            do {
                try process.run()
                process.waitUntilExit()
                guard process.terminationStatus != 0 else { return }
                errorMessage = "Shortcut “\(selection)” exited with status \(process.terminationStatus)."
            } catch {
                errorMessage = "Could not start Shortcut “\(selection)”: \(error.localizedDescription)"
            }
            DispatchQueue.main.async { [weak self] in self?.report?(errorMessage) }
        }
    }

    private func lockSession() {
        if Self.sessionIsLocked { return }
        guard CGPreflightPostEventAccess() else {
            report?("Password After Close could not lock. Allow Accessibility access in System Settings.")
            return
        }
        // Control-Command-Q is the standard macOS Lock Screen command.
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 12, keyDown: down) else { continue }
            event.flags = [.maskControl, .maskCommand]
            event.post(tap: .cghidEventTap)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            if !Self.sessionIsLocked { self?.report?("Password After Close could not confirm the Mac locked.") }
        }
    }

    private static var sessionIsLocked: Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return session?["CGSSessionScreenIsLocked"] as? Bool == true
    }
}

struct DeviceAudioControl: Hashable, Codable {
    enum Kind: String, Codable { case volume, mute }
    let uid: String
    let kind: Kind
    let element: UInt32
}

final class DeviceAudioOwnership {
    enum Reason: String, Codable { case quiet, fade }

    private struct Change: Codable {
        let reason: Reason
        let control: DeviceAudioControl
        let original: Double
        var applied: Double
    }

    private static let key = "ownedDeviceAudioChanges"
    private let defaults: UserDefaults
    private var changes: [Change]
    private var yielded: [Reason: Set<DeviceAudioControl>] = [:]
    private var unchanged: [Reason: [DeviceAudioControl: Double]] = [:]

    init(defaults: UserDefaults) {
        self.defaults = defaults
        changes = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([Change].self, from: $0) } ?? []
    }

    func manages(_ control: DeviceAudioControl, reason: Reason) -> Bool {
        changes.contains { $0.reason == reason && $0.control == control } || yielded[reason, default: []].contains(control)
    }

    @discardableResult
    func apply(_ reason: Reason, to controls: [DeviceAudioControl],
               read: (DeviceAudioControl) -> Double?, write: (DeviceAudioControl, Double) -> Bool,
               value: (Double) -> Double) -> Bool {
        let activeControls = Set(controls)
        restoreChanges(reason, retaining: activeControls, read: read, write: write)
        unchanged[reason] = unchanged[reason]?.filter { activeControls.contains($0.key) }
        var succeeded = !controls.isEmpty
        for control in controls where !yielded[reason, default: []].contains(control) {
            guard let current = read(control) else { succeeded = false; continue }
            let index = changes.firstIndex { $0.control == control }
            if let index, changes[index].reason != reason { continue }
            let expected = index.map { changes[$0].applied } ?? unchanged[reason]?[control]
            if let expected, !matches(current, expected) {
                if let index { changes.remove(at: index); persist() }
                unchanged[reason]?.removeValue(forKey: control)
                yielded[reason, default: []].insert(control)
                continue
            }
            let original = index.map { changes[$0].original } ?? current
            let target = value(original)
            if matches(target, current) {
                if index == nil { unchanged[reason, default: [:]][control] = current }
                continue
            }
            let change = Change(reason: reason, control: control, original: original, applied: target)
            let previous = index.map { changes[$0] }
            let writeIndex = index ?? changes.count
            if index == nil { changes.append(change) } else { changes[writeIndex] = change }
            persist()
            if write(control, target) {
                unchanged[reason]?.removeValue(forKey: control)
                if let actual = read(control), !matches(actual, current), !matches(actual, target) {
                    changes[writeIndex].applied = actual
                    persist()
                }
            } else {
                succeeded = false
                if let previous { changes[writeIndex] = previous } else { changes.remove(at: writeIndex) }
                persist()
            }
        }
        return succeeded
    }

    func restore(_ reason: Reason, read: (DeviceAudioControl) -> Double?, write: (DeviceAudioControl, Double) -> Bool) {
        restoreChanges(reason, retaining: [], read: read, write: write)
        yielded[reason] = nil
        unchanged[reason] = nil
    }

    private func restoreChanges(_ reason: Reason, retaining: Set<DeviceAudioControl>,
                                read: (DeviceAudioControl) -> Double?, write: (DeviceAudioControl, Double) -> Bool) {
        let previousCount = changes.count
        changes.removeAll { change in
            guard change.reason == reason, !retaining.contains(change.control),
                  let current = read(change.control) else { return false }
            return !matches(current, change.applied) || write(change.control, change.original)
        }
        if previousCount != changes.count { persist() }
    }

    private func persist() {
        if changes.isEmpty { defaults.removeObject(forKey: Self.key) }
        else if let data = try? JSONEncoder().encode(changes) { defaults.set(data, forKey: Self.key) }
    }

    private func matches(_ lhs: Double, _ rhs: Double) -> Bool { abs(lhs - rhs) < 0.002 }
}

private enum DeviceAudioHardware {
    private static let system = AudioObjectID(kAudioObjectSystemObject)

    static func controls(_ kind: DeviceAudioControl.Kind) -> [DeviceAudioControl] {
        var defaultOutput = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                       mScope: kAudioObjectPropertyScopeGlobal,
                                                       mElement: kAudioObjectPropertyElementMain)
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout.size(ofValue: device))
        guard AudioObjectGetPropertyData(system, &defaultOutput, 0, nil, &size, &device) == noErr,
              device != kAudioObjectUnknown, let uid = deviceUID(device) else { return [] }
        let main = DeviceAudioControl(uid: uid, kind: kind, element: kAudioObjectPropertyElementMain)
        if isSettable(main, device: device) { return [main] }
        var streamConfig = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
                                                       mScope: kAudioDevicePropertyScopeOutput,
                                                       mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyDataSize(device, &streamConfig, 0, nil, &size) == noErr,
              size >= MemoryLayout<AudioBufferList>.size else { return [] }
        let storage = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { storage.deallocate() }
        guard AudioObjectGetPropertyData(device, &streamConfig, 0, nil, &size, storage) == noErr else { return [] }
        let buffers = UnsafeMutableAudioBufferListPointer(storage.assumingMemoryBound(to: AudioBufferList.self))
        let channelCount = buffers.reduce(UInt32(0)) { $0 + $1.mNumberChannels }
        guard channelCount > 0 else { return [] }
        let channels = (1...channelCount).map { DeviceAudioControl(uid: uid, kind: kind, element: $0) }
        return channels.allSatisfy { isSettable($0, device: device) } ? channels : []
    }

    static func read(_ control: DeviceAudioControl) -> Double? {
        guard let device = device(for: control.uid) else { return nil }
        var address = address(for: control)
        if control.kind == .mute {
            var value: UInt32 = 0
            var size = UInt32(MemoryLayout.size(ofValue: value))
            return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr ? Double(value) : nil
        }
        var value: Float32 = 0
        var size = UInt32(MemoryLayout.size(ofValue: value))
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr ? Double(value) : nil
    }

    static func write(_ control: DeviceAudioControl, _ value: Double) -> Bool {
        guard value.isFinite, (0...1).contains(value), let device = device(for: control.uid) else { return false }
        var address = address(for: control)
        if control.kind == .mute {
            var encoded: UInt32 = value >= 0.5 ? 1 : 0
            return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout.size(ofValue: encoded)), &encoded) == noErr
        }
        var encoded = Float32(value)
        return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout.size(ofValue: encoded)), &encoded) == noErr
    }

    private static func isSettable(_ control: DeviceAudioControl, device: AudioObjectID) -> Bool {
        var address = address(for: control)
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(device, &address, &settable) == noErr && settable.boolValue
    }

    private static func address(for control: DeviceAudioControl) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: control.kind == .mute ? kAudioDevicePropertyMute : kAudioDevicePropertyVolumeScalar,
                                   mScope: kAudioDevicePropertyScopeOutput, mElement: control.element)
    }

    private static func deviceUID(_ device: AudioObjectID) -> String? {
        var property = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceUID,
                                                  mScope: kAudioObjectPropertyScopeGlobal,
                                                  mElement: kAudioObjectPropertyElementMain)
        var uid: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: uid))
        guard AudioObjectGetPropertyData(device, &property, 0, nil, &size, &uid) == noErr else { return nil }
        return uid?.takeRetainedValue() as String?
    }

    private static func device(for uid: String) -> AudioObjectID? {
        var property = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
                                                  mScope: kAudioObjectPropertyScopeGlobal,
                                                  mElement: kAudioObjectPropertyElementMain)
        let identifier = uid as CFString
        var uid = Unmanaged.passUnretained(identifier)
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout.size(ofValue: device))
        let result = withExtendedLifetime(identifier) {
            AudioObjectGetPropertyData(system, &property, UInt32(MemoryLayout.size(ofValue: uid)), &uid, &size, &device)
        }
        guard result == noErr,
              device != kAudioObjectUnknown else { return nil }
        return device
    }
}

private final class CleaningLock {
    var onInterruption: (() -> Void)?
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var timer: Timer?
    private var panel: NSPanel?
    private var ends: TimeInterval = 0

    func start() -> Bool {
        if tap != nil { return true }
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .leftMouseUp, .rightMouseDown,
                                    .rightMouseUp, .otherMouseDown, .otherMouseUp, .mouseMoved, .leftMouseDragged,
                                    .rightMouseDragged, .otherMouseDragged, .scrollWheel]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          options: .defaultTap, eventsOfInterest: mask, callback: { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let state = Unmanaged<CleaningLock>.fromOpaque(context).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                state.stop()
                state.onInterruption?()
                return Unmanaged.passUnretained(event)
            }
            if ProcessInfo.processInfo.systemUptime >= state.ends {
                state.stop()
                return Unmanaged.passUnretained(event)
            }
            if type == .keyDown && event.getIntegerValueField(.keyboardEventKeycode) == 53 { state.stop() }
            return nil
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()),
              let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else { return false }
        self.tap = tap
        self.source = source
        ends = ProcessInfo.processInfo.systemUptime + 60
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        let label = NSTextField(wrappingLabelWithString: "")
        label.alignment = .center
        label.frame = NSRect(x: 16, y: 14, width: 268, height: 48)
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 80), styleMask: [.titled, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.title = "Cleaning Lock"
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView?.addSubview(label)
        panel.center()
        panel.orderFrontRegardless()
        self.panel = panel

        let ends = ends
        label.stringValue = "Input is paused for 60 seconds.\nPress Esc to unlock."
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self, weak label] _ in
            let remaining = Int(ceil(ends - ProcessInfo.processInfo.systemUptime))
            if remaining <= 0 { self?.stop() }
            else { label?.stringValue = "Input is paused for \(remaining) seconds.\nPress Esc to unlock." }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        return true
    }

    func stop() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
        timer?.invalidate()
        timer = nil
        panel?.orderOut(nil)
        panel = nil
    }
}

private final class EjectionRequest: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() { lock.withLock { cancelled = true } }
}

final class DeviceBluetoothOwnership {
    enum Preparation { case ready, waiting, failed }

    private static let key = "ownedBluetoothPowerOff"
    private let defaults: UserDefaults
    private let read: () -> Bool?
    private let write: (Bool) -> Void
    private var requestedAt: Date?

    init(defaults: UserDefaults, read: @escaping () -> Bool?, write: @escaping (Bool) -> Void) {
        self.defaults = defaults
        self.read = read
        self.write = write
    }

    func prepare(now: Date) -> Preparation {
        guard let powered = read() else { return .failed }
        if !powered {
            requestedAt = nil
            return .ready
        }
        if let requestedAt { return now.timeIntervalSince(requestedAt) < 2 ? .waiting : .failed }
        if defaults.bool(forKey: Self.key) { return .ready }
        defaults.set(true, forKey: Self.key)
        requestedAt = now
        write(false)
        if read() == false {
            requestedAt = nil
            return .ready
        }
        return .waiting
    }

    func restore() {
        guard defaults.bool(forKey: Self.key), let powered = read() else { return }
        if !powered || requestedAt != nil { write(true) }
        requestedAt = nil
        if read() == true { defaults.removeObject(forKey: Self.key) }
    }
}

private enum BluetoothController {
    private struct Interface {
        let get: @convention(c) () -> Int32
        let set: @convention(c) (Int32) -> Void
    }

    private static let interface: Interface? = {
        // IOBluetooth has a public power getter. The preference setter is model- and OS-dependent.
        guard let handle = dlopen("/System/Library/Frameworks/IOBluetooth.framework/IOBluetooth", RTLD_LAZY | RTLD_LOCAL) else { return nil }
        guard let available = dlsym(handle, "IOBluetoothPreferencesAvailable"),
              unsafeBitCast(available, to: (@convention(c) () -> Int32).self)() != 0,
              let get = dlsym(handle, "IOBluetoothPreferenceGetControllerPowerState"),
              let set = dlsym(handle, "IOBluetoothPreferenceSetControllerPowerState") else {
            dlclose(handle)
            return nil
        }
        return Interface(get: unsafeBitCast(get, to: (@convention(c) () -> Int32).self),
                         set: unsafeBitCast(set, to: (@convention(c) (Int32) -> Void).self))
    }()

    static func read() -> Bool? {
        switch interface?.get() {
        case 0: return false
        case 1: return true
        default: return nil
        }
    }

    static func write(_ state: Bool) { interface?.set(state ? 1 : 0) }
}

private final class CapsLockSwitch {
    private static let key = "ownedCapsLockState"
    private let defaults: UserDefaults
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var original: Bool?
    private var lastArmed: Bool?
    var onChange: ((Bool) -> Void)?

    init(defaults: UserDefaults) { self.defaults = defaults }

    func synchronize(armed: Bool) -> Bool {
        if tap == nil && !start() { return false }
        if lastArmed == armed { return true }
        guard let current = Self.read() else { return false }
        if current != armed {
            remember(applied: armed)
            guard Self.write(armed) else {
                remember(applied: current)
                return false
            }
        }
        lastArmed = armed
        return true
    }

    private func start() -> Bool {
        guard CGPreflightListenEventAccess(), let original = Self.read(),
              let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap,
                                          options: .listenOnly, eventsOfInterest: 1 << CGEventType.flagsChanged.rawValue,
                                          callback: { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let state = Unmanaged<CapsLockSwitch>.fromOpaque(context).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                state.stop()
            } else if type == .flagsChanged && event.getIntegerValueField(.keyboardEventKeycode) == 57 {
                state.changed(armed: event.flags.contains(.maskAlphaShift))
            }
            return Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()),
              let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else { return false }
        self.original = original
        self.tap = tap
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    private func changed(armed: Bool) {
        guard lastArmed != armed else { return }
        lastArmed = armed
        remember(applied: armed)
        onChange?(armed)
    }

    private func remember(applied: Bool) {
        guard let original, original != applied else {
            defaults.removeObject(forKey: Self.key)
            return
        }
        defaults.set(["original": original, "applied": applied], forKey: Self.key)
    }

    func restore() {
        guard let change = defaults.dictionary(forKey: Self.key) as? [String: Bool],
              let original = change["original"], let applied = change["applied"], let current = Self.read() else { return }
        if current != applied || Self.write(original) { defaults.removeObject(forKey: Self.key) }
    }

    func stop() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
        original = nil
        lastArmed = nil
        restore()
    }

    static func read() -> Bool? {
        withHIDConnection { connection in
            var caps = false
            return IOHIDGetModifierLockState(connection, Int32(kIOHIDCapsLockState), &caps) == KERN_SUCCESS ? caps : nil
        }
    }

    private static func write(_ state: Bool) -> Bool {
        withHIDConnection { connection in
            guard IOHIDSetModifierLockState(connection, Int32(kIOHIDCapsLockState), state) == KERN_SUCCESS else { return false }
            var caps = false
            return IOHIDGetModifierLockState(connection, Int32(kIOHIDCapsLockState), &caps) == KERN_SUCCESS && caps == state
        } ?? false
    }

    private static func withHIDConnection<T>(_ operate: (io_connect_t) -> T?) -> T? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var connection: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, UInt32(kIOHIDParamConnectType), &connection) == KERN_SUCCESS else { return nil }
        defer { IOServiceClose(connection) }
        return operate(connection)
    }
}
