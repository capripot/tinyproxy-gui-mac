import Foundation
import TinyproxyCore

/// Starts tinyproxy with the Mac, before anyone logs in, but running as the current user.
///
/// It's a LaunchDaemon with a `UserName`, like `sudo brew services start --sudo-service-user` creates, under
/// the same label. We don't run `brew` itself with sudo: the user owns Homebrew's files, so any program
/// they run could change them and become root.
enum BootService {
    enum Failure: LocalizedError {
        case noServiceFile

        var errorDescription: String? {
            "tinyproxy's service file wasn't found in Homebrew. Try reinstalling tinyproxy with `brew reinstall tinyproxy`."
        }
    }

    static func start(brew: Brew) async throws {
        let (label, plist) = try daemon(brew: brew)
        let script = try (["set -e"]
            + TinyproxyService.labels.map(Administrator.removeDaemon)
            + [Administrator.installDaemon(label: label, plist: plist)]).joined(separator: "\n")
        try await Administrator.run(script, prompt: "Tinyproxy wants to start tinyproxy now and each time this Mac starts.")

        // A leftover login item would start a second tinyproxy at login. Removed last, so canceling changes nothing.
        if TinyproxyService.hasPlist(in: TinyproxyService.agentsFolder) {
            let result = await brew.run(["services", "stop", Brew.formula])
            // brew also fails after removing it, because it sees the new boot service. Only a remaining plist matters.
            if TinyproxyService.hasPlist(in: TinyproxyService.agentsFolder) {
                throw BrewError.commandFailed("brew services stop \(Brew.formula)", result.stderr)
            }
        }
    }

    /// Stops tinyproxy, and keeps it from starting at boot or login.
    static func stop(brew: Brew) async throws {
        let isAtBoot = await TinyproxyService.bootState() != nil
            || TinyproxyService.hasPlist(in: TinyproxyService.daemonsFolder)
        if isAtBoot {
            let script = TinyproxyService.labels.map(Administrator.removeDaemon).joined(separator: "\n")
            try await Administrator.run(script, prompt: "Tinyproxy wants to stop tinyproxy and no longer start it with this Mac.")
        }
        let isAtLogin = try await brew.serviceInfo().loaded
        if isAtLogin || !isAtBoot {
            try await brew.runChecked(["services", "stop", Brew.formula])
        }
    }

    /// Homebrew's own service definition, changed to run as the current user.
    static func daemon(brew: Brew) throws -> (label: String, plist: [String: Any]) {
        let folder = brew.prefix.appendingPathComponent("opt/\(Brew.formula)")
        for label in TinyproxyService.labels {
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("\(label).plist")),
                  let source = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
            else { continue }
            // Copy only what's needed: launchd reads this file as root.
            let keys = ["ProgramArguments", "WorkingDirectory", "EnvironmentVariables", "KeepAlive", "RunAtLoad"]
            var plist = source.filter { keys.contains($0.key) }
            plist["Label"] = label
            plist["UserName"] = NSUserName()
            return (label, plist)
        }
        throw Failure.noServiceFile
    }
}
