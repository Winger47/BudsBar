import Foundation
import IOBluetooth

/// Reports Bluetooth connects and disconnects the moment macOS knows about them,
/// so the app does not have to wait for its next periodic check.
public final class ConnectionWatcher: NSObject {
    private let onChange: () -> Void
    private var connectNotice: IOBluetoothUserNotification?
    private var disconnectNotices: [String: IOBluetoothUserNotification] = [:]

    public init(onChange: @escaping () -> Void) {
        self.onChange = onChange
        super.init()
        connectNotice = IOBluetoothDevice.register(
            forConnectNotifications: self, selector: #selector(connected(_:device:)))
    }

    deinit {
        connectNotice?.unregister()
        disconnectNotices.values.forEach { $0.unregister() }
    }

    @objc private func connected(_ notice: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        if let address = device.addressString {
            disconnectNotices[address]?.unregister()
            disconnectNotices[address] = device.register(
                forDisconnectNotification: self, selector: #selector(disconnected(_:device:)))
        }
        report()
    }

    @objc private func disconnected(_ notice: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        if let address = device.addressString {
            disconnectNotices.removeValue(forKey: address)?.unregister()
        }
        report()
    }

    /// Twice, because the device's own "is connected" flag can lag behind the notice.
    private func report() {
        for delay in [0.0, 0.7] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.onChange() }
        }
    }
}
