import Foundation

/// Where launchd has tinyproxy's service, and whether it's up.
package struct ServiceState: Sendable {
    package var running = false
    package var pid: Int32?
    package var lastExitCode: Int?
    package var startsAt: StartTime?
}

package enum StartTime: String, Codable, Sendable {
    /// A LaunchDaemon, started with the Mac.
    case boot
    /// A LaunchAgent, as registered by `brew services start`.
    case login
}

package enum TinyproxyService {
    /// Homebrew's label for the service, then the one it used before.
    package static let labels = ["sh.brew.tinyproxy", "homebrew.mxcl.tinyproxy"]
    package static let launchctl = URL(fileURLWithPath: "/bin/launchctl")
    package static let daemonsFolder = URL(fileURLWithPath: "/Library/LaunchDaemons")
    package static var agentsFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents")
    }

    package static func hasPlist(in folder: URL) -> Bool {
        labels.contains { FileManager.default.fileExists(atPath: folder.appendingPathComponent("\($0).plist").path) }
    }

    /// The service started at boot. `brew services info` can't see it without sudo, because it only
    /// looks in the user's launchd domains. `launchctl print` can, from any user.
    package static func bootState() async -> ServiceState? {
        for label in labels {
            let result = await Command.run(launchctl, ["print", "system/\(label)"])
            if result.succeeded { return parse(launchctlPrint: result.output) }
        }
        return nil
    }

    package static func parse(launchctlPrint output: String) -> ServiceState {
        // Top-level keys are indented by exactly one tab; nested ones by more.
        func value(_ key: String) -> Substring? {
            output.split(separator: "\n").first { $0.hasPrefix("\t\(key) = ") }?.dropFirst(key.count + 4)
        }
        let pid = value("pid").flatMap { Int32($0) }
        // "(never exited)", or "78: EX_CONFIG" for codes launchd has a name for.
        let exitCode = value("last exit code").flatMap { Int($0.prefix { $0.isNumber }) }
        return ServiceState(running: pid != nil, pid: pid, lastExitCode: exitCode, startsAt: .boot)
    }

    package static func state(brew: Brew) async throws -> ServiceState {
        let boot = await bootState()
        if let boot, boot.running { return boot }
        let info = try await brew.serviceInfo()
        if let boot, !info.running { return boot }
        return ServiceState(
            running: info.running,
            pid: info.running ? info.pid : nil,
            lastExitCode: info.exit_code,
            startsAt: info.loaded ? .login : nil
        )
    }
}
