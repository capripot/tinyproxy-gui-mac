import Foundation
import TinyproxyCore

/// The background helper. launchd starts it with the Mac, as the user who installed it (never as root).
/// It checks tinyproxy, reports to StatusCake, and gives the app the results over XPC.
@MainActor
final class Helper {
    private let checker = StatusChecker()
    private var clients: [ObjectIdentifier: NSXPCConnection] = [:]

    func start() {
        checker.onChange = { [weak self] in self?.broadcast($0) }
        checker.start()
    }

    func status(checkNow: Bool) async -> Data {
        // Right after launch there's no result yet, so wait for the first check.
        if checkNow || checker.snapshot.lastCheck == nil { await checker.refresh() }
        return Self.encode(checker.snapshot)
    }

    func settingsChanged() { checker.reloadSettings() }

    func add(_ connection: NSXPCConnection) { clients[ObjectIdentifier(connection)] = connection }
    func remove(_ id: ObjectIdentifier) { clients[id] = nil }

    private func broadcast(_ snapshot: StatusSnapshot) {
        let data = Self.encode(snapshot)
        for connection in clients.values {
            (connection.remoteObjectProxy as? HelperClientProtocol)?.statusChanged(data)
        }
    }

    private static func encode(_ snapshot: StatusSnapshot) -> Data {
        (try? JSONEncoder().encode(snapshot)) ?? Data()
    }
}

/// Receives XPC calls on background queues and passes them to the helper on the main actor.
final class Endpoint: NSObject, NSXPCListenerDelegate, HelperProtocol, Sendable {
    private let helper: Helper

    init(helper: Helper) { self.helper = helper }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        // Any user can look up a system-wide Mach service; only answer the one we run as.
        guard connection.effectiveUserIdentifier == getuid() else { return false }
        connection.exportedInterface = NSXPCInterface(with: HelperProtocol.self)
        connection.exportedObject = self
        connection.remoteObjectInterface = NSXPCInterface(with: HelperClientProtocol.self)
        let id = ObjectIdentifier(connection)
        connection.invalidationHandler = { [helper] in
            Task { @MainActor in helper.remove(id) }
        }
        // NSXPCConnection is thread-safe but not marked Sendable.
        nonisolated(unsafe) let newConnection = connection
        Task { @MainActor [helper] in
            helper.add(newConnection)
            newConnection.resume()
        }
        return true
    }

    func status(checkNow: Bool, reply: @escaping @Sendable (Data) -> Void) {
        Task { @MainActor [helper] in reply(await helper.status(checkNow: checkNow)) }
    }

    func settingsChanged() {
        Task { @MainActor [helper] in helper.settingsChanged() }
    }
}

guard getuid() != 0 else {
    FileHandle.standardError.write(Data("The helper must not run as root.\n".utf8))
    exit(1)
}

let helper = Helper()
let endpoint = Endpoint(helper: helper)
let listener = NSXPCListener(machServiceName: HelperInfo.label)
listener.delegate = endpoint
listener.resume()
helper.start()
RunLoop.main.run()
