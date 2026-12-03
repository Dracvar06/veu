import AudioToolbox
import CoreAudio
import Foundation

/// While you dictate, mutes the Mac's own speakers so a video or music playing on them
/// isn't written down too. Headphones are left alone: their sound doesn't reach the mic.
/// Sound comes back the moment you stop (and at the next launch if Veu ever crashed meanwhile).
enum SpeakerMute {
    private static var mutedDevice: AudioDeviceID?
    /// Set when the device can't mute and its volume was turned down instead.
    private static var savedVolume: Float32?
    private static let crashKey = "speakersMutedByVeu"

    /// True if any app is playing (or holding open) sound on the default output.
    static func somethingIsPlaying() -> Bool {
        guard let device = defaultOutput() else { return false }
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var running = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &running) == noErr && running != 0
    }

    /// True if sound now comes out of speakers in the room (not headphones).
    static var outputIsSpeaker: Bool { defaultOutput().map(isSpeaker) ?? false }

    /// True if you'd hear nothing: muted, or the volume at zero.
    static var outputIsSilent: Bool {
        guard let device = defaultOutput() else { return true }
        if let muted: UInt32 = get(device, kAudioDevicePropertyMute), muted != 0 { return true }
        let volume: Float32? = get(device, kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        return volume.map { $0 < 0.02 } ?? false
    }

    /// Mutes the default output if it's a speaker in the room (built-in, a display, AirPlay).
    static func muteIfSpeakers() {
        guard mutedDevice == nil, let device = defaultOutput(), isSpeaker(device) else { return }
        if let muted: UInt32 = get(device, kAudioDevicePropertyMute) {
            if muted != 0 { return }  // already silent
            if set(device, kAudioDevicePropertyMute, UInt32(1)) { remember(device, volume: nil); return }
        }
        let volumeKey = kAudioHardwareServiceDeviceProperty_VirtualMainVolume
        if let volume: Float32 = get(device, volumeKey), volume > 0, set(device, volumeKey, Float32(0)) {
            remember(device, volume: volume)
        }
    }

    static func restore() {
        guard let device = mutedDevice else { return }
        if let volume = savedVolume {
            _ = set(device, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, volume)
        } else {
            _ = set(device, kAudioDevicePropertyMute, UInt32(0))
        }
        mutedDevice = nil
        savedVolume = nil
        UserDefaults.standard.removeObject(forKey: crashKey)
    }

    /// If Veu quit while the speakers were muted, turn them back on.
    static func recoverAfterCrash() {
        guard let saved = UserDefaults.standard.object(forKey: crashKey) as? Float, let device = defaultOutput() else { return }
        mutedDevice = device
        savedVolume = saved >= 0 ? saved : nil
        restore()
    }

    /// For the `--speakers` test: what Veu sees, then a 0.3 s mute and restore.
    static func selfTest() {
        guard let device = defaultOutput() else { return print("no output device") }
        let muted: UInt32? = get(device, kAudioDevicePropertyMute)
        print("output \(device): speaker=\(isSpeaker(device)) mute=\(muted.map(String.init) ?? "n/a")")
        muteIfSpeakers()
        let after: UInt32? = get(device, kAudioDevicePropertyMute)
        print("while dictating: mute=\(after.map(String.init) ?? "n/a") volumeSaved=\(savedVolume.map { "\($0)" } ?? "no")")
        Thread.sleep(forTimeInterval: 0.3)
        restore()
        let back: UInt32? = get(device, kAudioDevicePropertyMute)
        print("after: mute=\(back.map(String.init) ?? "n/a") crashFlag=\(UserDefaults.standard.object(forKey: crashKey) != nil)")
    }

    private static func remember(_ device: AudioDeviceID, volume: Float32?) {
        mutedDevice = device
        savedVolume = volume
        UserDefaults.standard.set(volume ?? -1, forKey: crashKey)
    }

    // MARK: Core Audio

    private static func defaultOutput() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        return status == noErr && device != 0 ? device : nil
    }

    private static func isSpeaker(_ device: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var transport = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &transport) == noErr else { return false }
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn:
            // The built-in output is "headphones" when something is plugged into the jack.
            let source: UInt32? = get(device, kAudioDevicePropertyDataSource)
            return source != fourCC("hdpn")
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort, kAudioDeviceTransportTypeAirPlay:
            return true
        default:
            return false  // Bluetooth, USB and others: often headphones, so leave them playing
        }
    }

    private static func fourCC(_ s: String) -> UInt32 {
        s.utf8.reduce(0) { $0 << 8 | UInt32($1) }
    }

    private static func get<T>(_ device: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> T? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput,
                                                 mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(device, &address) else { return nil }
        var size = UInt32(MemoryLayout<T>.size)
        let value = UnsafeMutablePointer<T>.allocate(capacity: 1)
        defer { value.deallocate() }
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, value) == noErr else { return nil }
        return value.pointee
    }

    private static func set<T>(_ device: AudioDeviceID, _ selector: AudioObjectPropertySelector, _ newValue: T) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var settable = DarwinBoolean(false)
        guard AudioObjectHasProperty(device, &address),
              AudioObjectIsPropertySettable(device, &address, &settable) == noErr, settable.boolValue else { return false }
        return withUnsafeBytes(of: newValue) { bytes in
            AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(bytes.count), bytes.baseAddress!) == noErr
        }
    }
}
