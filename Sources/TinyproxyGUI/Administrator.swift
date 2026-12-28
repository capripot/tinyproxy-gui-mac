import Foundation
import TinyproxyCore

enum AdministratorError: LocalizedError {
    case canceled
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .canceled: "Canceled."
        case let .failed(message): message.isEmpty ? "The administrator command failed." : message
        }
    }
}

/// Runs shell scripts as root, after macOS asks for an administrator's password.
///
/// Scripts must only run system tools and only read values that are part of the script itself:
/// a file the user can write to could be swapped while the password prompt is open.
enum Administrator {
    static func run(_ script: String, prompt: String) async throws {
        // Passed as arguments, so nothing needs AppleScript quoting.
        let result = await Command.run(URL(fileURLWithPath: "/usr/bin/osascript"), [
            "-e", "on run argv",
            "-e", "do shell script (item 1 of argv) with prompt (item 2 of argv) with administrator privileges",
            "-e", "end run",
            script, prompt,
        ])
        guard !result.succeeded else { return }
        if result.stderr.contains("(-128)") { throw AdministratorError.canceled }
        throw AdministratorError.failed(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func quote(_ string: String) -> String {
        "'" + string.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Script lines that unload a LaunchDaemon and delete its plist, if it's there.
    static func removeDaemon(label: String) -> String {
        """
        /bin/launchctl bootout system/\(label) 2>/dev/null || true
        /bin/rm -f \(quote(daemonPlist(label).path))
        """
    }

    /// Script lines that install a LaunchDaemon's plist and load it.
    static func installDaemon(label: String, plist: [String: Any]) throws -> String {
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        let path = quote(daemonPlist(label).path)
        // launchd may still be shutting down the previous instance, and refuses to load a new one until it's gone.
        return """
            echo \(data.base64EncodedString()) | /usr/bin/base64 -D > \(path)
            /usr/sbin/chown root:wheel \(path)
            /bin/chmod 644 \(path)
            /bin/launchctl enable system/\(label)
            tries=0
            until /bin/launchctl bootstrap system \(path); do
                tries=$((tries + 1))
                if [ $tries -ge 10 ]; then exit 1; fi
                /bin/sleep 1
            done
            """
    }

    static func daemonPlist(_ label: String) -> URL {
        TinyproxyService.daemonsFolder.appendingPathComponent("\(label).plist")
    }
}
