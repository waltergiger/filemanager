#if os(Windows)
import Foundation
import WinSDK

/// Tells when the addresses of this PC change: Wi-Fi, VPN or cable coming and going.
enum WindowsNetworkWatch {
    static func start(_ changed: @escaping @Sendable () -> Void) {
        let thread = Thread {
            // With no handle and no overlapped state the call simply waits for the next change.
            while NotifyAddrChange(nil, nil) == 0 {
                // A change comes as a burst of notifications, and a new address is usable a moment later.
                Thread.sleep(forTimeInterval: 2)
                changed()
            }
        }
        thread.name = "dualis.reachability"
        thread.start()
    }
}
#endif
