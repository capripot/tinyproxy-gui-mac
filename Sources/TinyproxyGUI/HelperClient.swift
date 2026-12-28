import Foundation
import TinyproxyCore

/// The app's end of the XPC connection to the helper.
@MainActor
final class HelperClient {
    var onStatus: ((StatusSnapshot) -> Void)?
    var onDisconnect: (() -> Void)?

    private var connection: NSXPCConnection?
    /// Whether the helper answered on the current connection.
    private var hasAnswered = false

    /// Returns nil if the helper doesn't answer.
    func status(checkNow: Bool) async -> StatusSnapshot? {
        let connection = connect()
        // A check runs a few brew commands, and the first one after boot can be slow.
        let data: Data? = await withCheckedContinuation { continuation in
            let reply = OneTimeReply(continuation)
            let proxy = connection.remoteObjectProxyWithErrorHandler { _ in reply.send(nil) } as? HelperProtocol
            guard let proxy else { return reply.send(nil) }
            proxy.status(checkNow: checkNow) { reply.send($0) }
            DispatchQueue.global().asyncAfter(deadline: .now() + 90) { reply.send(nil) }
        }
        if data != nil, self.connection === connection { hasAnswered = true }
        return data.flatMap(Self.decode)
    }

    func settingsChanged() {
        (connect().remoteObjectProxy as? HelperProtocol)?.settingsChanged()
    }

    func disconnect() {
        // Cleared first, so its invalidation isn't reported as a lost connection.
        let old = connection
        connection = nil
        hasAnswered = false
        old?.invalidate()
    }

    private func connect() -> NSXPCConnection {
        if let connection { return connection }
        // `.privileged` looks the name up among system-wide services. It doesn't give the helper any privileges.
        let new = NSXPCConnection(machServiceName: HelperInfo.label, options: .privileged)
        new.remoteObjectInterface = NSXPCInterface(with: HelperProtocol.self)
        new.exportedInterface = NSXPCInterface(with: HelperClientProtocol.self)
        new.exportedObject = StatusReceiver { [weak self] snapshot in self?.onStatus?(snapshot) }
        let id = ObjectIdentifier(new)
        let lost: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in self?.connectionLost(id) }
        }
        new.interruptionHandler = lost
        new.invalidationHandler = lost
        new.resume()
        connection = new
        return new
    }

    private func connectionLost(_ id: ObjectIdentifier) {
        guard let connection, ObjectIdentifier(connection) == id else { return }
        let wasConnected = hasAnswered
        disconnect()
        // If it never answered, leave retrying to the once-a-minute update rather than looping here.
        guard wasConnected else { return }
        // Give launchd a moment to restart the helper.
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            // Someone else reconnected in the meantime.
            guard self.connection == nil else { return }
            onDisconnect?()
        }
    }

    fileprivate nonisolated static func decode(_ data: Data) -> StatusSnapshot? {
        try? JSONDecoder().decode(StatusSnapshot.self, from: data)
    }
}

private final class StatusReceiver: NSObject, HelperClientProtocol, Sendable {
    private let handler: @MainActor @Sendable (StatusSnapshot) -> Void

    init(handler: @escaping @MainActor @Sendable (StatusSnapshot) -> Void) { self.handler = handler }

    func statusChanged(_ snapshot: Data) {
        guard let snapshot = HelperClient.decode(snapshot) else { return }
        Task { @MainActor [handler] in handler(snapshot) }
    }
}

/// XPC calls back with a reply or an error on any queue, and we add a timeout: only the first one counts.
private final class OneTimeReply: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data?, Never>?

    init(_ continuation: CheckedContinuation<Data?, Never>) { self.continuation = continuation }

    func send(_ data: Data?) {
        lock.lock()
        let continuation = continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(returning: data)
    }
}
