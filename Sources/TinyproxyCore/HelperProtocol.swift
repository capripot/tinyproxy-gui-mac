import Foundation

package enum HelperInfo {
    /// The helper's launchd label and the name of its Mach service.
    package static let label = "com.capripot.tinyproxy-gui.helper"
}

/// What the app asks the helper, over XPC. Snapshots travel as JSON-encoded `StatusSnapshot`s.
@objc package protocol HelperProtocol {
    /// Replies with the latest snapshot, after a new check if `checkNow` is set.
    func status(checkNow: Bool, reply: @escaping @Sendable (Data) -> Void)
    /// Tells the helper to read the settings file again.
    func settingsChanged()
}

/// What the helper tells the app, over the same connection.
@objc package protocol HelperClientProtocol {
    func statusChanged(_ snapshot: Data)
}
