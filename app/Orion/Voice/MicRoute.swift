import CoreAudio
import Foundation

/// What the default input is, and when it changes. A Bluetooth mic drops the headset to a low-quality profile, so wake listening pauses on one.
enum MicRoute {
    private nonisolated static var defaultInputAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                   mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    nonisolated static func defaultInputIsBluetooth() -> Bool {
        var address = defaultInputAddress
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
              device != kAudioObjectUnknown else { return false }
        var transport = UInt32(0)
        size = UInt32(MemoryLayout<UInt32>.size)
        var tAddress = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType,
                                                  mScope: kAudioObjectPropertyScopeGlobal,
                                                  mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(device, &tAddress, 0, nil, &size, &transport) == noErr else { return false }
        return transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }

    /// Calls `f` whenever the default input device changes. Keep the token; dropping it removes the listener.
    nonisolated static func onDefaultInputChange(_ f: @escaping @Sendable () -> Void) -> AnyObject {
        Listener(f)
    }

    private nonisolated final class Listener: @unchecked Sendable {
        private let block: AudioObjectPropertyListenerBlock
        private var address = MicRoute.defaultInputAddress
        init(_ f: @escaping @Sendable () -> Void) {
            block = { _, _ in f() }
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main, block)
        }
        deinit {
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main, block)
        }
    }
}
