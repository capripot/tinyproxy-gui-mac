import AppKit
import TinyproxyCore

/// Installs the helper as a LaunchDaemon that runs as the current user.
///
/// `SMAppService` would be the modern way, but it can't set the user a daemon runs as at install time,
/// and it's meant for apps signed with a developer certificate, which this one isn't.
enum HelperInstaller {
    /// A copy outside the app, so that moving or deleting the app doesn't break the helper.
    static let installedExecutable = URL(fileURLWithPath: "/Library/PrivilegedHelperTools/\(HelperInfo.label)")

    static var bundledExecutable: URL? {
        Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("TinyproxyHelper")
    }

    /// The user the installed helper runs as, if there is one.
    static var installedUser: String? {
        guard let data = try? Data(contentsOf: Administrator.daemonPlist(HelperInfo.label)),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        return plist["UserName"] as? String
    }

    /// Another user's helper doesn't count: it only talks to that user.
    static var isInstalled: Bool { installedUser == NSUserName() }

    static var isOutdated: Bool {
        guard isInstalled, let bundled = bundledExecutable else { return false }
        return !FileManager.default.contentsEqual(atPath: bundled.path, andPath: installedExecutable.path)
    }

    static func install() async throws {
        guard let bundled = bundledExecutable, FileManager.default.isExecutableFile(atPath: bundled.path) else {
            throw AdministratorError.failed("The helper is missing from the app. Try downloading or building the app again.")
        }
        try await Administrator.run(
            installScript(bundled: bundled),
            prompt: "Tinyproxy wants to install its helper, which starts with this Mac."
        )
    }

    static func uninstall() async throws {
        let script = """
            \(Administrator.removeDaemon(label: HelperInfo.label))
            /bin/rm -f \(Administrator.quote(installedExecutable.path))
            """
        try await Administrator.run(script, prompt: "Tinyproxy wants to remove its helper.")
    }

    static func installScript(bundled: URL) throws -> String {
        let plist: [String: Any] = [
            "Label": HelperInfo.label,
            "ProgramArguments": [installedExecutable.path],
            "UserName": NSUserName(),
            // brew needs HOME and USER.
            "EnvironmentVariables": ["HOME": NSHomeDirectory(), "USER": NSUserName()],
            "MachServices": [HelperInfo.label: true],
            "RunAtLoad": true,
            "KeepAlive": true,
        ]
        let folder = Administrator.quote(installedExecutable.deletingLastPathComponent().path)
        // The copied executable never runs as root, so it's fine that the user can write to the original.
        return try """
            set -e
            \(Administrator.removeDaemon(label: HelperInfo.label))
            [ -d \(folder) ] || /usr/bin/install -d -o root -g wheel -m 755 \(folder)
            /usr/bin/install -o root -g wheel -m 755 \(Administrator.quote(bundled.path)) \(Administrator.quote(installedExecutable.path))
            \(Administrator.installDaemon(label: HelperInfo.label, plist: plist))
            """
    }
}

/// The helper's menu items, and the dialogs that ask before changing anything.
@MainActor
enum HelperDialog {
    enum Action {
        case install, update, reinstall, uninstall

        var menuTitle: String { "\(verb) Helper…" }

        var verb: String {
            switch self {
            case .install: "Install"
            case .update: "Update"
            case .reinstall: "Reinstall"
            case .uninstall: "Uninstall"
            }
        }
    }

    static func actions(for monitor: TinyproxyMonitor) -> [Action] {
        switch monitor.helperState {
        case .notInstalled: [.install]
        case .notResponding: [.reinstall, .uninstall]
        case .connecting, .running: monitor.helperOutdated ? [.update, .uninstall] : [.uninstall]
        }
    }

    static func present(_ action: Action, for monitor: TinyproxyMonitor) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "\(action.verb) the Tinyproxy helper?"
        if action == .uninstall {
            alert.informativeText = """
                Checks and online status reporting will only run while this app is open. \
                tinyproxy itself isn't affected.
                """
        } else {
            alert.informativeText = """
                The helper checks tinyproxy and sends the online status reports in the background. It starts with \
                your Mac, before you log in, and keeps running when this app is closed.

                It runs as you, not as root. macOS will ask for an administrator's password to install it.
                """
            if let user = HelperInstaller.installedUser, user != NSUserName() {
                alert.informativeText += "\n\nThis replaces the helper that \(user) installed on this Mac."
            }
        }
        alert.addButton(withTitle: action.verb)
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task {
            if action == .uninstall {
                await monitor.uninstallHelper()
            } else {
                await monitor.installHelper()
            }
        }
    }
}
