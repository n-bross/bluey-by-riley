import CoreAudio
import XCTest
@testable import GooglyMac

final class MacToolsTests: XCTestCase {

    // MARK: - TeamsMute.mutedState(fromLabel:)

    func testMutedStateGermanLabelsFromTeamsAX() {
        // Labels meaning the microphone is currently muted (true)
        XCTAssertEqual(TeamsMute.mutedState(fromLabel: "Mikrofon wieder aktivieren"), true)
        XCTAssertEqual(TeamsMute.mutedState(fromLabel: "Stummschaltung aufheben"), true)
        XCTAssertEqual(TeamsMute.mutedState(fromLabel: "Stummschaltung des Mikrofons aufheben (⌘⇧M)"), true)
        XCTAssertEqual(TeamsMute.mutedState(fromLabel: "Stumm aufheben"), true)
        XCTAssertEqual(TeamsMute.mutedState(fromLabel: "Mikrofon einschalten"), true)
        XCTAssertEqual(TeamsMute.mutedState(fromLabel: "Mikrofon ist stummgeschaltet"), true)

        // Labels meaning the microphone is currently unmuted / live (false)
        XCTAssertEqual(TeamsMute.mutedState(fromLabel: "Mikrofon stummschalten"), false)
        XCTAssertEqual(TeamsMute.mutedState(fromLabel: "Stumm schalten"), false)
        XCTAssertEqual(TeamsMute.mutedState(fromLabel: "Mikrofon deaktivieren"), false)
        XCTAssertEqual(TeamsMute.mutedState(fromLabel: "Mikrofon ausschalten"), false)

        // Ambiguous or unrelated labels (nil)
        XCTAssertNil(TeamsMute.mutedState(fromLabel: ""))
        XCTAssertNil(TeamsMute.mutedState(fromLabel: "   "))
        XCTAssertNil(TeamsMute.mutedState(fromLabel: "Mikrofon"))
        XCTAssertNil(TeamsMute.mutedState(fromLabel: "Besprechung verlassen"))
    }

    func testMutedStateEnglishLabelsFromTeamsAX() {
        // Labels meaning muted (true)
        XCTAssertEqual(TeamsMute.mutedState(fromLabel: "Unmute"), true)
        XCTAssertEqual(TeamsMute.mutedState(fromLabel: "Unmute microphone (⌘⇧M)"), true)
        XCTAssertEqual(TeamsMute.mutedState(fromLabel: "Turn on microphone"), true)
        XCTAssertEqual(TeamsMute.mutedState(fromLabel: "UNMUTE"), true)

        // Labels meaning unmuted / live (false)
        XCTAssertEqual(TeamsMute.mutedState(fromLabel: "Mute"), false)
        XCTAssertEqual(TeamsMute.mutedState(fromLabel: "Mute microphone (⌘⇧M)"), false)
        XCTAssertEqual(TeamsMute.mutedState(fromLabel: "Turn off microphone"), false)
        XCTAssertEqual(TeamsMute.mutedState(fromLabel: "MUTE"), false)

        // Ambiguous or unrelated labels (nil)
        XCTAssertNil(TeamsMute.mutedState(fromLabel: "Microphone"))
        XCTAssertNil(TeamsMute.mutedState(fromLabel: "Leave meeting"))
    }

    // MARK: - TeamsMute.isMuteButton(identifier:label:)

    func testIsMuteButtonIdentifiers() {
        XCTAssertTrue(TeamsMute.isMuteButton(identifier: "microphone-button", label: nil))
        XCTAssertTrue(TeamsMute.isMuteButton(identifier: "toggle-mute", label: ""))
        XCTAssertTrue(TeamsMute.isMuteButton(identifier: "MICROPHONE-BUTTON", label: nil))
        XCTAssertTrue(TeamsMute.isMuteButton(identifier: "microphone-button", label: "Mikrofoneinstellungen"))
        XCTAssertFalse(TeamsMute.isMuteButton(identifier: "hangup-button", label: "Auflegen"))
    }

    func testIsMuteButtonGermanAndEnglishLabels() {
        // Positive German & English labels
        XCTAssertTrue(TeamsMute.isMuteButton(identifier: nil, label: "Mikrofon stummschalten"))
        XCTAssertTrue(TeamsMute.isMuteButton(identifier: nil, label: "Stummschaltung aufheben"))
        XCTAssertTrue(TeamsMute.isMuteButton(identifier: nil, label: "Mikrofon wieder aktivieren"))
        XCTAssertTrue(TeamsMute.isMuteButton(identifier: nil, label: "Mikrofon einschalten"))
        XCTAssertTrue(TeamsMute.isMuteButton(identifier: nil, label: "Mikrofon"))
        XCTAssertTrue(TeamsMute.isMuteButton(identifier: nil, label: "Mute"))
        XCTAssertTrue(TeamsMute.isMuteButton(identifier: nil, label: "Unmute microphone"))
        XCTAssertTrue(TeamsMute.isMuteButton(identifier: nil, label: "Turn off microphone"))

        // Excluded settings / device / mute-all buttons (from teams_ax.lua)
        XCTAssertFalse(TeamsMute.isMuteButton(identifier: nil, label: "Mikrofoneinstellungen"))
        XCTAssertFalse(TeamsMute.isMuteButton(identifier: nil, label: "Mikrofongerät wechseln"))
        XCTAssertFalse(TeamsMute.isMuteButton(identifier: nil, label: "Alle stummschalten"))
        XCTAssertFalse(TeamsMute.isMuteButton(identifier: nil, label: "Mute all"))
        XCTAssertFalse(TeamsMute.isMuteButton(identifier: nil, label: "Microphone settings"))
        XCTAssertFalse(TeamsMute.isMuteButton(identifier: nil, label: "Microphone options"))
        XCTAssertFalse(TeamsMute.isMuteButton(identifier: nil, label: "Audio-Einstellungen für Mikrofon"))
        XCTAssertFalse(TeamsMute.isMuteButton(identifier: nil, label: "Select microphone device"))

        // Unrelated or empty
        XCTAssertFalse(TeamsMute.isMuteButton(identifier: nil, label: nil))
        XCTAssertFalse(TeamsMute.isMuteButton(identifier: nil, label: ""))
        XCTAssertFalse(TeamsMute.isMuteButton(identifier: nil, label: "Kamera ausschalten"))
    }

    func testTeamsToggleNeedsAConfirmedFlip() {
        XCTAssertTrue(TeamsMute.didToggle(from: .muted, to: .unmuted))
        XCTAssertFalse(TeamsMute.didToggle(from: .muted, to: .muted), "A slow label is unconfirmed, not a reason to toggle again")
        XCTAssertFalse(TeamsMute.didToggle(from: .unknown, to: .unknown))
        XCTAssertTrue(TeamsMute.didToggle(from: .unknown, to: .muted))
    }

    // MARK: - MicMute.chooseControl

    func testMicMuteControlPrefersMasterAndOtherwiseNeedsEveryChannel() {
        let main = kAudioObjectPropertyElementMain
        XCTAssertEqual(MicMute.chooseControl(channels: 2, settableMute: { $0 == main }, settableVolume: { _ in true }), .mute([main]))
        XCTAssertEqual(MicMute.chooseControl(channels: 2, settableMute: { $0 != main }, settableVolume: { _ in false }), .mute([1, 2]))
        // Stereo with a mute only on channel 1: never report device-wide mute from half the channels.
        XCTAssertEqual(MicMute.chooseControl(channels: 2, settableMute: { $0 == 1 }, settableVolume: { $0 != main }), .volume([1, 2]))
        XCTAssertNil(MicMute.chooseControl(channels: 2, settableMute: { $0 == 1 }, settableVolume: { $0 == 1 }))
    }

    // MARK: - MicMute.match(_:in:defaultID:)

    func testMicMuteDeviceMatching() {
        let builtIn = MicMute.Device(id: 10, name: "MacBook Pro Microphone", uid: "builtin-mic")
        let exactShort = MicMute.Device(id: 11, name: "MacBook Pro", uid: "short-mic")
        let wireless = MicMute.Device(id: 20, name: "Wireless microphone", uid: "wireless-mic")
        let shure = MicMute.Device(id: 30, name: "Shure MV7 USB", uid: "shure-mv7")
        let devices = [builtIn, exactShort, wireless, shure]

        // Exact match takes priority over earlier partial match
        XCTAssertEqual(MicMute.match("MacBook Pro", in: devices, defaultID: 20), exactShort)
        XCTAssertEqual(MicMute.match("Wireless microphone", in: devices, defaultID: 10), wireless)

        // Case-insensitive contains fallback
        XCTAssertEqual(MicMute.match("wireless", in: devices, defaultID: 10), wireless)
        XCTAssertEqual(MicMute.match("SHURE", in: devices, defaultID: 10), shure)
        XCTAssertEqual(MicMute.match("mv7", in: devices, defaultID: 10), shure)

        // Nil or empty name falls back to default input device
        XCTAssertEqual(MicMute.match(nil, in: devices, defaultID: 20), wireless)
        XCTAssertEqual(MicMute.match("", in: devices, defaultID: 30), shure)
        XCTAssertEqual(MicMute.match("   ", in: devices, defaultID: 10), builtIn)

        // Unmatched non-empty name returns nil (does not silently fall back to default)
        XCTAssertNil(MicMute.match("Nonexistent Studio Mic", in: devices, defaultID: 20))

        // Nil or missing default ID when name is nil
        XCTAssertNil(MicMute.match(nil, in: devices, defaultID: nil))
        XCTAssertNil(MicMute.match(nil, in: devices, defaultID: 999))
        XCTAssertNil(MicMute.match("Wireless", in: [], defaultID: 20))
    }

    // MARK: - Smoke Tests

    func testMicMuteInputDevicesAndObserverSmoke() {
        let devices = MicMute.inputDevices()
        for device in devices {
            XCTAssertNotEqual(device.id, kAudioObjectUnknown)
            XCTAssertFalse(device.name.isEmpty)
            XCTAssertFalse(device.uid.isEmpty)
        }

        // Default lookup and observer lifecycle must not crash even on headless hosts.
        let defaultDevice = MicMute.defaultInputDevice()
        _ = MicMute.device(named: nil)
        let observer = MicMuteObserver(device: defaultDevice) {}
        observer.invalidate()
        observer.invalidate()
    }

    func testTeamsMuteStateLocalizedDescriptions() {
        let states: [TeamsMute.State] = [.notRunning, .noAccess, .noCall, .muted, .unmuted, .unknown]
        for state in states {
            XCTAssertFalse(state.localizedDescription.isEmpty)
        }
        XCTAssertEqual(TeamsMute.bundleIdentifiers, ["com.microsoft.teams2", "com.microsoft.teams"])
    }
}
