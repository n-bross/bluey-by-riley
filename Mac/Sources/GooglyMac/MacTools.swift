import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreAudio
import Foundation

// MARK: - CoreAudio Microphone Mute Control

/// Native CoreAudio microphone discovery and mute control (no macOS permissions required).
enum MicMute {
    struct Device: Identifiable, Hashable, Sendable {
        let id: AudioDeviceID
        let name: String
        let uid: String
    }

    private static let volumeLock = NSLock()
    /// Stores previous input volume scalars keyed by device UID and element for devices that lack a settable mute control.
    private static var savedVolumes: [String: Float32] = [:]
    private static let mutedVolumeThreshold: Float32 = 0.001

    /// Returns all CoreAudio devices that expose at least one input stream.
    static func inputDevices() -> [Device] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr,
              size > 0 else {
            return []
        }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceIDs) == noErr else {
            return []
        }
        return deviceIDs
            .filter { hasInputStreams($0) }
            .compactMap { makeDevice($0) }
    }

    /// Returns the system's current default input device, if available.
    static func defaultInputDevice() -> Device? {
        guard let deviceID = defaultInputDeviceID(), hasInputStreams(deviceID) else { return nil }
        return makeDevice(deviceID)
    }

    /// Resolves a microphone by exact name, then case-insensitive substring match,
    /// falling back to the default input device when `named` is `nil` or empty.
    static func device(named name: String? = nil) -> Device? {
        match(name, in: inputDevices(), defaultID: defaultInputDeviceID())
    }

    /// Pure device-matching logic: exact name match, else case-insensitive contains,
    /// else default input device when `name` is `nil` or empty.
    static func match(_ name: String?, in devices: [Device], defaultID: AudioDeviceID?) -> Device? {
        if let rawName = name {
            let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                if let exact = devices.first(where: { $0.name == rawName || $0.name == trimmed }) {
                    return exact
                }
                if let partial = devices.first(where: { $0.name.localizedCaseInsensitiveContains(trimmed) }) {
                    return partial
                }
                return nil
            }
        }
        guard let defaultID else { return nil }
        return devices.first(where: { $0.id == defaultID })
    }

    /// Which control mutes this input. A master (element 0) control is preferred; without one, every input channel
    /// must carry its own writable control, or a stereo mic would only be half muted. Read and write use the same one.
    enum Control: Equatable {
        case mute([AudioObjectPropertyElement])
        case volume([AudioObjectPropertyElement])
    }

    /// Picks the mute control from what the device offers. Pure, so the choice can be tested without hardware.
    static func chooseControl(channels: Int, settableMute: (AudioObjectPropertyElement) -> Bool,
                              settableVolume: (AudioObjectPropertyElement) -> Bool) -> Control? {
        let main = kAudioObjectPropertyElementMain
        let perChannel = channels > 0 ? (1...channels).map { AudioObjectPropertyElement($0) } : []
        if settableMute(main) { return .mute([main]) }
        if !perChannel.isEmpty, perChannel.allSatisfy(settableMute) { return .mute(perChannel) }
        if settableVolume(main) { return .volume([main]) }
        if !perChannel.isEmpty, perChannel.allSatisfy(settableVolume) { return .volume(perChannel) }
        return nil
    }

    static func control(for deviceID: AudioDeviceID) -> Control? {
        chooseControl(channels: inputChannelCount(deviceID),
                      settableMute: { isSettable(kAudioDevicePropertyMute, element: $0, on: deviceID) },
                      settableVolume: { isSettable(kAudioDevicePropertyVolumeScalar, element: $0, on: deviceID) })
    }

    /// Reads whether the device's input is currently muted, through the same control `setMuted` writes.
    /// Muted means every element of that control is muted (or at volume <= 0.001).
    static func isMuted(_ device: Device) -> Bool? {
        switch control(for: device.id) {
        case .mute(let elements):
            var all = true
            for element in elements {
                guard let value = readMute(device.id, element: element) else { return nil }
                all = all && value
            }
            return all
        case .volume(let elements):
            var all = true
            for element in elements {
                guard let value = readVolume(device.id, element: element) else { return nil }
                all = all && value <= mutedVolumeThreshold
            }
            return all
        case nil:
            return nil
        }
    }

    /// Sets the muted state on the device's input via its chosen control. Without a mute control the input volume
    /// is set to 0 and the previous level per element is saved and restored on unmute.
    @discardableResult
    static func setMuted(_ muted: Bool, on device: Device) -> Bool {
        switch control(for: device.id) {
        case .mute(let elements):
            return elements.allSatisfy { writeMute(muted, device.id, element: $0) }
        case .volume(let elements):
            let key = storageKey(for: device)
            return elements.allSatisfy { element in
                let slot = "\(key)#\(element)"
                if muted {
                    let current = readVolume(device.id, element: element)
                    guard writeVolume(0, device.id, element: element) else { return false }
                    if let current, current > mutedVolumeThreshold {
                        volumeLock.lock(); savedVolumes[slot] = current; volumeLock.unlock()
                    }
                    return true
                }
                volumeLock.lock(); let saved = savedVolumes.removeValue(forKey: slot); volumeLock.unlock()
                if let saved { return writeVolume(min(max(saved, 0.05), 1.0), device.id, element: element) }
                if let current = readVolume(device.id, element: element), current > mutedVolumeThreshold { return true }
                return writeVolume(1.0, device.id, element: element)
            }
        case nil:
            return false
        }
    }

    /// Toggles the mute state of the device and returns the confirmed resulting muted state, or `nil` on failure.
    static func toggle(_ device: Device) -> Bool? {
        guard let currentlyMuted = isMuted(device) else { return nil }
        let target = !currentlyMuted
        guard setMuted(target, on: device), let result = isMuted(device), result == target else { return nil }
        return result
    }

    // MARK: Internal CoreAudio Helpers

    static func defaultInputDeviceID() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID: AudioDeviceID = kAudioObjectUnknown
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID) == noErr,
              deviceID != kAudioObjectUnknown else {
            return nil
        }
        return deviceID
    }

    private static func hasInputStreams(_ deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        let status = AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size)
        return status == noErr && size > 0
    }

    private static func makeDevice(_ deviceID: AudioDeviceID) -> Device? {
        guard deviceID != kAudioObjectUnknown else { return nil }
        let name = stringProperty(kAudioObjectPropertyName, on: deviceID) ?? "Unbekanntes Mikrofon"
        let uid = stringProperty(kAudioDevicePropertyDeviceUID, on: deviceID) ?? String(deviceID)
        return Device(id: deviceID, name: name, uid: uid)
    }

    private static func stringProperty(_ selector: AudioObjectPropertySelector, on objectID: AudioObjectID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(objectID, &address) else { return nil }
        var cfValue: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &cfValue)
        guard status == noErr, let cfString = cfValue?.takeRetainedValue() else { return nil }
        return cfString as String
    }

    private static func inputAddress(_ selector: AudioObjectPropertySelector,
                                     _ element: AudioObjectPropertyElement) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeInput, mElement: element)
    }

    private static func isSettable(_ selector: AudioObjectPropertySelector, element: AudioObjectPropertyElement,
                                   on deviceID: AudioDeviceID) -> Bool {
        var address = inputAddress(selector, element)
        return AudioObjectHasProperty(deviceID, &address) && isPropertySettable(deviceID, address: &address)
    }

    /// Number of input channels, summed over all input streams.
    private static func inputChannelCount(_ deviceID: AudioDeviceID) -> Int {
        var address = inputAddress(kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func readMute(_ deviceID: AudioDeviceID, element: AudioObjectPropertyElement) -> Bool? {
        var address = inputAddress(kAudioDevicePropertyMute, element)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value != 0
    }

    private static func writeMute(_ muted: Bool, _ deviceID: AudioDeviceID, element: AudioObjectPropertyElement) -> Bool {
        var address = inputAddress(kAudioDevicePropertyMute, element)
        var value: UInt32 = muted ? 1 : 0
        return AudioObjectSetPropertyData(deviceID, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr
    }

    private static func readVolume(_ deviceID: AudioDeviceID, element: AudioObjectPropertyElement) -> Float32? {
        var address = inputAddress(kAudioDevicePropertyVolumeScalar, element)
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func writeVolume(_ volume: Float32, _ deviceID: AudioDeviceID, element: AudioObjectPropertyElement) -> Bool {
        var address = inputAddress(kAudioDevicePropertyVolumeScalar, element)
        var value = volume
        return AudioObjectSetPropertyData(deviceID, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value) == noErr
    }

    private static func isPropertySettable(_ objectID: AudioObjectID, address: inout AudioObjectPropertyAddress) -> Bool {
        var settable: DarwinBoolean = false
        let status = AudioObjectIsPropertySettable(objectID, &address, &settable)
        return status == noErr && settable.boolValue
    }

    private static func storageKey(for device: Device) -> String {
        device.uid.isEmpty ? "id:\(device.id)" : device.uid
    }
}

// MARK: - CoreAudio Mute & Default Input Observer

/// Observes CoreAudio mute property changes on a microphone and system default input device changes
/// via `AudioObjectAddPropertyListenerBlock` (no polling timers) and notifies on the main queue.
final class MicMuteObserver {
    private struct ListenerRegistration {
        let objectID: AudioObjectID
        let address: AudioObjectPropertyAddress
        let block: AudioObjectPropertyListenerBlock
    }

    private let lock = NSLock()
    private let listenerQueue = DispatchQueue(label: "com.googly.mac.mic-mute-observer", qos: .utility)
    private let onChange: () -> Void

    private var pinnedDeviceID: AudioDeviceID?
    private var defaultListener: ListenerRegistration?
    private var deviceListeners: [ListenerRegistration] = []
    private var invalidated = false

    /// Starts observing `device` (or the current default input device when `device` is `nil`)
    /// as well as default input device changes. `onChange` is always invoked on the main queue.
    init(device: MicMute.Device? = nil, onChange: @escaping () -> Void) {
        self.pinnedDeviceID = device?.id
        self.onChange = onChange
        installDefaultInputListener()
        let initialDeviceID = device?.id ?? MicMute.defaultInputDeviceID()
        rebindDeviceListeners(to: initialDeviceID)
    }

    deinit {
        invalidate()
    }

    /// Switches observation to a specific device, or `nil` to track the system default input device.
    func observe(device: MicMute.Device?) {
        lock.lock()
        guard !invalidated else {
            lock.unlock()
            return
        }
        pinnedDeviceID = device?.id
        lock.unlock()

        let targetID = device?.id ?? MicMute.defaultInputDeviceID()
        rebindDeviceListeners(to: targetID)
    }

    /// Removes all registered CoreAudio property listeners and suppresses further callbacks.
    func invalidate() {
        lock.lock()
        guard !invalidated else {
            lock.unlock()
            return
        }
        invalidated = true
        let defaultReg = defaultListener
        defaultListener = nil
        let deviceRegs = deviceListeners
        deviceListeners = []
        lock.unlock()

        if let defaultReg {
            removeListener(defaultReg)
        }
        for reg in deviceRegs {
            removeListener(reg)
        }
    }

    private func installDefaultInputListener() {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            self.handleDefaultInputDeviceChanged()
        }
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            listenerQueue,
            block
        )
        guard status == noErr else { return }

        let registration = ListenerRegistration(
            objectID: AudioObjectID(kAudioObjectSystemObject),
            address: address,
            block: block
        )
        lock.lock()
        if invalidated {
            lock.unlock()
            removeListener(registration)
            return
        }
        defaultListener = registration
        lock.unlock()
    }

    private func handleDefaultInputDeviceChanged() {
        lock.lock()
        let isStopped = invalidated
        let pinned = pinnedDeviceID
        lock.unlock()
        guard !isStopped else { return }

        if pinned == nil {
            rebindDeviceListeners(to: MicMute.defaultInputDeviceID())
        }
        notifyMainQueue()
    }

    private func rebindDeviceListeners(to deviceID: AudioDeviceID?) {
        lock.lock()
        let oldListeners = deviceListeners
        deviceListeners = []
        let isStopped = invalidated
        lock.unlock()

        for reg in oldListeners {
            removeListener(reg)
        }
        guard !isStopped, let deviceID, deviceID != kAudioObjectUnknown else { return }

        var newListeners: [ListenerRegistration] = []
        // Listen to exactly the control MicMute reads and writes (master or every channel).
        let watched: (AudioObjectPropertySelector, [AudioObjectPropertyElement])?
        switch MicMute.control(for: deviceID) {
        case .mute(let elements): watched = (kAudioDevicePropertyMute, elements)
        case .volume(let elements): watched = (kAudioDevicePropertyVolumeScalar, elements)
        case nil: watched = nil
        }
        for element in watched?.1 ?? [] {
            var address = AudioObjectPropertyAddress(
                mSelector: watched!.0,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: element
            )
            if AudioObjectHasProperty(deviceID, &address),
               let reg = addDeviceListener(deviceID: deviceID, address: address) {
                newListeners.append(reg)
            }
        }

        lock.lock()
        if invalidated {
            lock.unlock()
            for reg in newListeners {
                removeListener(reg)
            }
            return
        }
        deviceListeners = newListeners
        lock.unlock()
    }

    private func addDeviceListener(
        deviceID: AudioDeviceID,
        address: AudioObjectPropertyAddress
    ) -> ListenerRegistration? {
        var mutableAddress = address
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.notifyMainQueue()
        }
        let status = AudioObjectAddPropertyListenerBlock(deviceID, &mutableAddress, listenerQueue, block)
        guard status == noErr else { return nil }
        return ListenerRegistration(objectID: deviceID, address: address, block: block)
    }

    private func removeListener(_ registration: ListenerRegistration) {
        var address = registration.address
        _ = AudioObjectRemovePropertyListenerBlock(registration.objectID, &address, listenerQueue, registration.block)
    }

    private func notifyMainQueue() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let isStopped = self.invalidated
            self.lock.unlock()
            guard !isStopped else { return }
            self.onChange()
        }
    }
}

// MARK: - Microsoft Teams Accessibility Mute Control

/// Controls and inspects Microsoft Teams Desktop mute state via the macOS Accessibility API.
enum TeamsMute {
    enum State: Equatable, Sendable {
        case notRunning
        case noAccess
        case noCall
        case muted
        case unmuted
        case unknown

        /// German user-facing status label.
        var localizedDescription: String {
            switch self {
            case .notRunning: "Teams läuft nicht"
            case .noAccess: "Bedienungshilfen-Zugriff fehlt"
            case .noCall: "Kein Teams-Anruf aktiv"
            case .muted: "Teams stummgeschaltet"
            case .unmuted: "Teams-Mikrofon aktiv"
            case .unknown: "Teams-Status unbekannt"
            }
        }
    }

    /// Supported Microsoft Teams Desktop bundle identifiers (New Teams and Classic Teams).
    static let bundleIdentifiers: [String] = [
        "com.microsoft.teams2",
        "com.microsoft.teams",
    ]

    private static let axTimeoutSeconds: Float = 0.5
    private static let maxSearchDepth = 40
    private static let maxVisitedNodes = 4000

    private static let axQueueKey = DispatchSpecificKey<Void>()
    private static let axQueue: DispatchQueue = {
        let queue = DispatchQueue(label: "com.googly.mac.teams-ax", qos: .userInitiated)
        queue.setSpecific(key: axQueueKey, value: ())
        return queue
    }()

    // Accessed exclusively on `axQueue`.
    private static var cachedPid: pid_t?
    private static var cachedButton: AXUIElement?

    private static let knownMuteIdentifiers: Set<String> = [
        "microphone-button",
        "toggle-mute",
    ]

    private static let muteLabelKeywords: [String] = [
        "mikrofon",
        "microphone",
        "stummschalt",
        "mute",
    ]

    private static let excludedLabelKeywords: [String] = [
        "einstellung",
        "gerät",
        "alle stumm",
        "mute all",
        "setting",
        "option",
        "audio",
        "device",
    ]

    /// Label substrings indicating the microphone is currently muted (action will unmute or status says muted).
    private static let mutedIndicators: [String] = [
        "wieder aktivieren",
        "stummschaltung aufheben",
        "stumm aufheben",
        "einschalten",
        "unmute",
        "turn on microphone",
        "ist stummgeschaltet",
    ]

    /// Label substrings indicating the microphone is currently live/unmuted (action will mute).
    private static let unmutedIndicators: [String] = [
        "stummschalten",
        "stumm schalten",
        "deaktivieren",
        "ausschalten",
        "turn off microphone",
        "mute",
    ]

    /// Whether any supported Microsoft Teams Desktop process is currently running.
    static var isTeamsRunning: Bool {
        runningTeamsApplication() != nil
    }

    /// Whether this process currently has macOS Accessibility trust.
    static var hasAccessibility: Bool {
        AXIsProcessTrusted()
    }

    /// Prompts the user to grant Accessibility permission in System Settings.
    static func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    /// Pure heuristic checking whether an Accessibility button represents the Teams microphone mute toggle.
    static func isMuteButton(identifier: String?, label: String?) -> Bool {
        if let identifier {
            let normalizedID = identifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if knownMuteIdentifiers.contains(normalizedID) {
                return true
            }
        }
        guard let label else { return false }
        let low = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !low.isEmpty else { return false }
        guard muteLabelKeywords.contains(where: { low.contains($0) }) else { return false }
        if excludedLabelKeywords.contains(where: { low.contains($0) }) {
            return false
        }
        return true
    }

    /// Pure parser deriving whether Teams is currently muted (`true`), live (`false`), or unknown (`nil`)
    /// from the mute button's German or English Accessibility label.
    static func mutedState(fromLabel label: String) -> Bool? {
        let low = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !low.isEmpty else { return nil }

        // Check muted indicators first because "unmute" contains "mute".
        if mutedIndicators.contains(where: { low.contains($0) })
            || ((low.contains("stummschaltung") || low.contains("stumm")) && low.contains("aufheben")) {
            return true
        }
        if unmutedIndicators.contains(where: { low.contains($0) }) {
            return false
        }
        return nil
    }

    /// Searches the running Teams process for its active call mute button using breadth-first search.
    /// Executes all Accessibility calls on a dedicated serial queue with a 0.5 s messaging timeout.
    static func findMuteButton() -> AXUIElement? {
        performOnAXQueue {
            findMuteButtonOnAXQueue(allowCache: true).button
        }
    }

    /// Reads the current Teams mute state off the main thread (the AX tree walk can take a moment).
    static func currentState() async -> State {
        await runOnAXQueue { readStateOnAXQueue().state }
    }

    /// Reads the current Microsoft Teams mute state. Blocks; never call it on the main thread.
    static func state() -> State {
        performOnAXQueue {
            readStateOnAXQueue().state
        }
    }

    /// Toggles the Microsoft Teams microphone mute state, sending at most one toggle:
    /// 1. Direct `AXPress` on the mute button (no focus change)
    /// 2. Only if the press was refused: `Cmd+Shift+M` posted to the Teams PID (no focus change, never global)
    /// After an accepted action the state is polled for up to ~2 s. If Teams doesn't confirm the change in that time,
    /// `.unknown` is returned instead of trying another toggle (a second one could undo a slow first one).
    static func toggle() async -> State {
        let initial = await runOnAXQueue { () -> (pid: pid_t?, button: AXUIElement?, state: State) in
            let first = readStateOnAXQueue()
            if first.state == .noCall {
                cachedButton = nil
                return readStateOnAXQueue()
            }
            return first
        }

        switch initial.state {
        case .notRunning, .noAccess, .noCall:
            return initial.state
        case .muted, .unmuted, .unknown:
            break
        }

        guard let pid = initial.pid else { return .notRunning }
        let beforeState = initial.state

        var accepted = false
        if let button = initial.button {
            accepted = await runOnAXQueue { () -> Bool in
                AXUIElementSetMessagingTimeout(button, axTimeoutSeconds)
                return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
            }
        }
        if !accepted {
            await runOnAXQueue { postCmdShiftM(to: pid) }
        }
        return await awaitToggle(from: beforeState)
    }

    /// Polls until Teams shows the toggled state; `.unknown` when it doesn't within the deadline.
    private static func awaitToggle(from before: State) async -> State {
        for _ in 0..<13 {
            try? await Task.sleep(nanoseconds: 150_000_000)
            let after = await runOnAXQueue { readStateOnAXQueue().state }
            if didToggle(from: before, to: after) { return after }
            if after == .notRunning || after == .noAccess { return after }
        }
        return .unknown
    }

    // MARK: Private Accessibility Helpers (axQueue)

    private static func performOnAXQueue<T>(_ body: () -> T) -> T {
        if DispatchQueue.getSpecific(key: axQueueKey) != nil {
            return body()
        }
        return axQueue.sync(execute: body)
    }

    private static func runOnAXQueue<T>(_ body: @escaping () -> T) async -> T {
        await withCheckedContinuation { continuation in
            axQueue.async {
                continuation.resume(returning: body())
            }
        }
    }

    private static func runningTeamsApplication() -> NSRunningApplication? {
        for bundleID in bundleIdentifiers {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .first(where: { !$0.isTerminated }) {
                return app
            }
        }
        return nil
    }

    private static func readStateOnAXQueue() -> (pid: pid_t?, button: AXUIElement?, state: State) {
        guard let app = runningTeamsApplication() else {
            cachedPid = nil
            cachedButton = nil
            return (nil, nil, .notRunning)
        }
        let pid = app.processIdentifier
        guard hasAccessibility else {
            return (pid, nil, .noAccess)
        }
        let lookup = findMuteButtonOnAXQueue(allowCache: true)
        guard let button = lookup.button else {
            return (pid, nil, .noCall)
        }
        let labels = buttonLabels(of: button)
        for label in labels {
            if let muted = mutedState(fromLabel: label) {
                return (pid, button, muted ? .muted : .unmuted)
            }
        }
        if !labels.isEmpty, let muted = mutedState(fromLabel: labels.joined(separator: " ")) {
            return (pid, button, muted ? .muted : .unmuted)
        }
        return (pid, button, .unknown)
    }

    private static func findMuteButtonOnAXQueue(allowCache: Bool) -> (pid: pid_t?, button: AXUIElement?) {
        guard let app = runningTeamsApplication() else {
            cachedPid = nil
            cachedButton = nil
            return (nil, nil)
        }
        let pid = app.processIdentifier
        guard hasAccessibility else { return (pid, nil) }

        if allowCache, cachedPid == pid, let cached = cachedButton, isValidCachedMuteButton(cached) {
            return (pid, cached)
        }

        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, axTimeoutSeconds)
        AXUIElementSetAttributeValue(axApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(axApp, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)

        guard let windows: [AXUIElement] = axAttribute(axApp, kAXWindowsAttribute), !windows.isEmpty else {
            cachedPid = pid
            cachedButton = nil
            return (pid, nil)
        }

        let focusedWindow: AXUIElement? = axAttribute(axApp, kAXFocusedWindowAttribute)
        let prioritizedWindows = prioritizeCallWindows(windows, focusedWindow: focusedWindow)

        var visited = 0
        var strongFallback: AXUIElement?
        var weakFallback: AXUIElement?

        for window in prioritizedWindows {
            if visited >= maxVisitedNodes { break }
            AXUIElementSetMessagingTimeout(window, axTimeoutSeconds)

            var queue: [(element: AXUIElement, depth: Int)] = [(window, 0)]
            var head = 0

            while head < queue.count, visited < maxVisitedNodes {
                let (element, depth) = queue[head]
                head += 1
                visited += 1

                AXUIElementSetMessagingTimeout(element, axTimeoutSeconds)
                let role: String = axAttribute(element, kAXRoleAttribute) ?? ""

                if role == (kAXButtonRole as String) {
                    let domID: String? = axAttribute(element, "AXDOMIdentifier")
                    let labels = buttonLabels(of: element)
                    let combinedLabel = labels.isEmpty ? nil : labels.joined(separator: " ")

                    if let domID, knownMuteIdentifiers.contains(domID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) {
                        cachedPid = pid
                        cachedButton = element
                        return (pid, element)
                    }

                    if isMuteButton(identifier: domID, label: combinedLabel) {
                        let hasKnownState = labels.contains { mutedState(fromLabel: $0) != nil }
                        if hasKnownState, strongFallback == nil {
                            strongFallback = element
                        } else if weakFallback == nil {
                            weakFallback = element
                        }
                    }
                }

                if depth < maxSearchDepth,
                   let children: [AXUIElement] = axAttribute(element, kAXChildrenAttribute),
                   !children.isEmpty {
                    let nextDepth = depth + 1
                    for child in children {
                        queue.append((child, nextDepth))
                    }
                }
            }
        }

        let resolved = strongFallback ?? weakFallback
        cachedPid = pid
        cachedButton = resolved
        return (pid, resolved)
    }

    private static func isValidCachedMuteButton(_ button: AXUIElement) -> Bool {
        AXUIElementSetMessagingTimeout(button, axTimeoutSeconds)
        guard let role: String = axAttribute(button, kAXRoleAttribute), role == (kAXButtonRole as String) else {
            return false
        }
        let domID: String? = axAttribute(button, "AXDOMIdentifier")
        let labels = buttonLabels(of: button)
        let combinedLabel = labels.isEmpty ? nil : labels.joined(separator: " ")
        guard combinedLabel != nil || (domID?.isEmpty == false) else { return false }
        return isMuteButton(identifier: domID, label: combinedLabel)
    }

    private static func prioritizeCallWindows(
        _ windows: [AXUIElement],
        focusedWindow: AXUIElement?
    ) -> [AXUIElement] {
        let scored = windows.enumerated().map { index, window -> (window: AXUIElement, score: Int, index: Int) in
            AXUIElementSetMessagingTimeout(window, axTimeoutSeconds)
            let title = (axAttribute(window, kAXTitleAttribute) as String? ?? "").lowercased()
            var score = 0

            let callKeywords = ["besprechung", "meeting", "anruf", "call", "huddle"]
            let mainTabPrefixes = ["chat |", "aktivität |", "activity |", "kalender |", "calendar |", "teams |"]

            if callKeywords.contains(where: { title.contains($0) }) {
                score += 100
            }
            if !title.isEmpty && !mainTabPrefixes.contains(where: { title.hasPrefix($0) }) {
                score += 20
            }
            if let focusedWindow, CFEqual(window, focusedWindow) {
                score += 10
            }
            return (window, score, index)
        }
        return scored
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }
            .map(\.window)
    }

    private static func buttonLabels(of element: AXUIElement) -> [String] {
        let keys = [kAXDescriptionAttribute, kAXTitleAttribute, kAXHelpAttribute]
        var result: [String] = []
        for key in keys {
            if let raw: String = axAttribute(element, key) {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, !result.contains(trimmed) {
                    result.append(trimmed)
                }
            }
        }
        return result
    }

    static func didToggle(from before: State, to after: State) -> Bool {
        switch before {
        case .muted: return after == .unmuted
        case .unmuted: return after == .muted
        case .unknown: return after == .muted || after == .unmuted
        case .notRunning, .noAccess, .noCall: return false
        }
    }

    private static func postCmdShiftM(to pid: pid_t) {
        let source = CGEventSource(stateID: .hidSystemState)
        let flags: CGEventFlags = [.maskCommand, .maskShift]
        let keyCode = CGKeyCode(kVK_ANSI_M)

        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return
        }
        keyDown.flags = flags
        keyUp.flags = flags

        keyDown.postToPid(pid)
        keyUp.postToPid(pid)
    }

    private static func axAttribute<T>(_ element: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success,
              let value else {
            return nil
        }
        if T.self == AXUIElement.self {
            guard CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            return (value as! AXUIElement) as? T
        }
        if T.self == [AXUIElement].self {
            guard let array = value as? [AnyObject] else { return nil }
            return array.compactMap { item -> AXUIElement? in
                CFGetTypeID(item) == AXUIElementGetTypeID() ? (item as! AXUIElement) : nil
            } as? T
        }
        return value as? T
    }
}
