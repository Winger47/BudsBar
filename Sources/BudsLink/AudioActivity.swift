import CoreAudio
import Foundation

/// Tells whether this Mac is sending or recording sound through the earbuds right now.
public enum AudioActivity {
    public static func isActive(bluetoothAddress: String) -> Bool {
        // Audio device IDs contain the Bluetooth address, with different separators.
        let wanted = hexDigits(bluetoothAddress)
        guard wanted.count == 12 else { return false }
        return devices().contains { hexDigits(uid($0) ?? "").contains(wanted) && isRunning($0) }
    }

    private static func hexDigits(_ text: String) -> String { text.uppercased().filter(\.isHexDigit) }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private static func devices() -> [AudioObjectID] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var property = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &property, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &property, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    private static func uid(_ device: AudioObjectID) -> String? {
        var property = address(kAudioDevicePropertyDeviceUID)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(device, &property, 0, nil, &size, $0)
        }
        guard status == noErr, let value = value else { return nil }
        return value.takeRetainedValue() as String
    }

    private static func isRunning(_ device: AudioObjectID) -> Bool {
        var property = address(kAudioDevicePropertyDeviceIsRunningSomewhere)
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(device, &property, 0, nil, &size, &running) == noErr && running != 0
    }
}
