import Foundation

/// Settings shared by the app and the helper. A file rather than `UserDefaults`, because the helper
/// also runs before the user logs in. Only the user can read it: the Push URL works like a password.
package struct Settings: Codable, Sendable {
    package var pushURL: URL?

    package init(pushURL: URL? = nil) { self.pushURL = pushURL }

    private static let legacyPushURLKey = "statusCakePushURL"

    private static var file: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Tinyproxy/settings.json")
    }

    package static func load() -> Settings {
        guard let data = try? Data(contentsOf: file) else { return Settings() }
        return (try? JSONDecoder().decode(Settings.self, from: data)) ?? Settings()
    }

    package func save() throws {
        let fm = FileManager.default
        let folder = Self.file.deletingLastPathComponent()
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(self).write(to: Self.file, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.file.path)
    }

    /// Moves the Push URL that version 2.0 kept in the app's preferences.
    package static func migrateFromUserDefaults() {
        let defaults = UserDefaults.standard
        guard let string = defaults.string(forKey: legacyPushURLKey) else { return }
        if !FileManager.default.fileExists(atPath: file.path) {
            guard (try? Settings(pushURL: StatusCake.validatedPushURL(string)).save()) != nil else { return }
        }
        defaults.removeObject(forKey: legacyPushURLKey)
    }
}
