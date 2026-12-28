import Foundation

/// Thin wrapper around the `brew` executable.
package struct Brew: Sendable {
    package static let formula = "tinyproxy"

    package let executable: URL

    /// GUI apps don't inherit the shell PATH, so look in the standard Homebrew locations first.
    package static func locate() -> Brew? {
        var candidates = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew", "/home/linuxbrew/.linuxbrew/bin/brew"]
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            candidates += path.split(separator: ":").map { "\($0)/brew" }
        }
        let fm = FileManager.default
        return candidates.first { fm.isExecutableFile(atPath: $0) }
            .map { Brew(executable: URL(fileURLWithPath: $0)) }
    }

    /// e.g. /opt/homebrew
    package var prefix: URL { executable.deletingLastPathComponent().deletingLastPathComponent() }

    package func run(_ arguments: [String]) async -> CommandResult {
        var environment = ProcessInfo.processInfo.environment
        let basePath = "\(executable.deletingLastPathComponent().path):/usr/bin:/bin:/usr/sbin:/sbin"
        environment["PATH"] = environment["PATH"].map { "\(basePath):\($0)" } ?? basePath
        environment["HOMEBREW_NO_ENV_HINTS"] = "1"
        environment["HOMEBREW_NO_COLOR"] = "1"
        return await Command.run(executable, arguments, environment: environment)
    }

    /// Runs a command and throws its error output if it fails.
    package func runChecked(_ arguments: [String]) async throws {
        let result = await run(arguments)
        guard result.succeeded else {
            throw BrewError.commandFailed("brew " + arguments.joined(separator: " "), result.stderr)
        }
    }

    // MARK: - JSON models

    package struct FormulaInfo: Decodable {
        package struct Versions: Decodable { package let stable: String? }
        package struct Installed: Decodable { package let version: String }

        package let versions: Versions
        package let revision: Int?
        package let installed: [Installed]
        package let linked_keg: String?
        package let outdated: Bool?

        package var installedVersion: String? { linked_keg ?? installed.last?.version }
        package var latestVersion: String? {
            guard let stable = versions.stable else { return nil }
            if let revision, revision > 0 { return "\(stable)_\(revision)" }
            return stable
        }
    }

    package struct ServiceInfo: Decodable {
        package let running: Bool
        package let loaded: Bool
        package let pid: Int32?
        package let exit_code: Int?
        package let status: String?
    }

    package func formulaInfo() async throws -> FormulaInfo {
        let result = await run(["info", "--json=v2", Self.formula])
        guard result.succeeded else { throw BrewError.commandFailed("brew info", result.stderr) }
        struct Wrapper: Decodable { let formulae: [FormulaInfo] }
        guard let info = try JSONDecoder().decode(Wrapper.self, from: result.stdout).formulae.first else {
            throw BrewError.commandFailed("brew info", "Formula \(Self.formula) not found.")
        }
        return info
    }

    package func serviceInfo() async throws -> ServiceInfo {
        let result = await run(["services", "info", "--json", Self.formula])
        guard result.succeeded else { throw BrewError.commandFailed("brew services info", result.stderr) }
        guard let info = try JSONDecoder().decode([ServiceInfo].self, from: result.stdout).first else {
            throw BrewError.commandFailed("brew services info", "No service information for \(Self.formula).")
        }
        return info
    }
}

package enum BrewError: LocalizedError {
    case commandFailed(String, String)

    package var errorDescription: String? {
        switch self {
        case let .commandFailed(command, message):
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return "`\(command)` failed" + (trimmed.isEmpty ? "." : ":\n\(trimmed)")
        }
    }
}
