import AppKit
import Foundation
import TinyproxyCore

/// The UI's state. The checks themselves run in the helper when it's installed, otherwise in this app.
@MainActor
final class TinyproxyMonitor: ObservableObject {
    static let serviceChangeTimeout: TimeInterval = 30
    static let brewWebsite = URL(string: "https://brew.sh/")!

    enum HelperState { case notInstalled, connecting, running, notResponding }

    @Published private(set) var status = StatusSnapshot()
    @Published private(set) var helperState = HelperState.notInstalled
    @Published private(set) var helperOutdated = false
    @Published private(set) var busyMessage: String?
    @Published private(set) var isChangingService = false
    @Published var showBrewMissingAlert = false
    @Published var showInstallPrompt = false
    @Published var errorMessage: String?
    /// StatusCake push URL; reporting is on when it's set.
    @Published private(set) var pushURL: URL?

    private let localChecker = StatusChecker()
    private let helper = HelperClient()
    private var installPrompted = false
    private var pollTimer: Timer?

    private var brew: Brew? { Brew.locate() }
    var isBusy: Bool { busyMessage != nil || isChangingService }

    init() {
        Settings.migrateFromUserDefaults()
        pushURL = Settings.load().pushURL
    }

    func start() {
        guard pollTimer == nil else { return }
        localChecker.onChange = { [weak self] snapshot in
            guard let self, self.helperState != .running else { return }
            self.apply(snapshot)
        }
        helper.onStatus = { [weak self] snapshot in
            guard let self, self.helperState == .running else { return }
            self.apply(snapshot)
        }
        helper.onDisconnect = { [weak self] in
            Task { await self?.update(checkNow: false) }
        }
        // The helper sends changes as they happen; this notices when it stops answering, or comes back.
        pollTimer = Timer.scheduledTimer(withTimeInterval: StatusChecker.pollInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.update(checkNow: false) }
        }
        helperOutdated = HelperInstaller.isOutdated
        Task { await update(checkNow: false) }
    }

    // MARK: - Status

    func refresh() async { await update(checkNow: true) }

    /// Gets the status from the helper. Without one, or if it doesn't answer, this app does the checks.
    private func update(checkNow: Bool) async {
        guard HelperInstaller.isInstalled else {
            helperState = .notInstalled
            helper.disconnect()
            await checkLocally(checkNow: checkNow)
            return
        }
        if helperState == .notInstalled { helperState = .connecting }
        guard let snapshot = await helper.status(checkNow: checkNow) else {
            // It may have been uninstalled while we waited.
            helperState = HelperInstaller.isInstalled ? .notResponding : .notInstalled
            await checkLocally(checkNow: checkNow)
            return
        }
        helperState = .running
        localChecker.stop()
        apply(snapshot)
    }

    private func checkLocally(checkNow: Bool) async {
        localChecker.start()
        if checkNow { await localChecker.refresh() }
    }

    private func apply(_ snapshot: StatusSnapshot) {
        guard snapshot != status else { return }
        let previous = status
        status = snapshot

        if !snapshot.brewAvailable && previous.brewAvailable { showBrewMissingAlert = true }
        // Only alert when the error is new, not again after each failed check.
        if let error = snapshot.error, error != previous.error { errorMessage = error }

        // Ask once per launch; the window keeps an Install button afterwards.
        if snapshot.installed == false && !installPrompted && !isBusy {
            installPrompted = true
            showInstallPrompt = true
        }
    }

    // MARK: - Actions

    /// Starts or stops the service depending on its current state, then waits until the process
    /// is actually up (or gone): launchd returns as soon as it has loaded or unloaded the job.
    func toggleService() async {
        guard let brew else {
            showBrewMissingAlert = true
            return
        }
        guard !isBusy else { return }
        isChangingService = true
        defer { isChangingService = false }

        let shouldRun = !status.running
        guard await report({
            if shouldRun {
                try await BootService.start(brew: brew)
            } else {
                try await BootService.stop(brew: brew)
            }
        }) else {
            await refresh()
            return
        }

        let deadline = Date().addingTimeInterval(Self.serviceChangeTimeout)
        while Date() < deadline {
            if let service = try? await TinyproxyService.state(brew: brew), service.running == shouldRun { break }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        await refresh()
    }

    func install() async {
        await perform("Installing tinyproxy with Homebrew…") { try await $0.runChecked(["install", Brew.formula]) }
    }

    func upgrade() async {
        let wasRunning = status.running
        let startsAtBoot = status.startsAt == .boot
        let upgraded = await perform("Upgrading tinyproxy…") { try await $0.runChecked(["upgrade", Brew.formula]) }
        guard upgraded, wasRunning else { return }
        await perform("Restarting tinyproxy…") { brew in
            if startsAtBoot {
                try await BootService.start(brew: brew)
            } else {
                try await brew.runChecked(["services", "restart", Brew.formula])
            }
        }
    }

    @discardableResult
    private func perform(_ message: String, _ action: (Brew) async throws -> Void) async -> Bool {
        guard let brew else {
            showBrewMissingAlert = true
            return false
        }
        guard !isBusy else { return false }
        busyMessage = message
        let succeeded = await report { try await action(brew) }
        busyMessage = nil
        await refresh()
        return succeeded
    }

    /// Runs an action and shows its error, unless the user canceled the password prompt.
    private func report(_ action: () async throws -> Void) async -> Bool {
        do {
            try await action()
            return true
        } catch AdministratorError.canceled {
            return false
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func openBrewWebsite() {
        NSWorkspace.shared.open(Self.brewWebsite)
    }

    // MARK: - Helper

    func installHelper() async {
        await changeHelper("Installing the helper…", HelperInstaller.install)
    }

    func uninstallHelper() async {
        await changeHelper("Removing the helper…", HelperInstaller.uninstall)
    }

    private func changeHelper(_ message: String, _ action: () async throws -> Void) async {
        guard !isBusy else { return }
        busyMessage = message
        _ = await report(action)
        helper.disconnect()
        helperOutdated = HelperInstaller.isOutdated
        await update(checkNow: false)
        busyMessage = nil
    }

    // MARK: - Online status reporting

    func setPushURL(_ url: URL?) {
        guard url != pushURL else { return }
        do {
            try Settings(pushURL: url).save()
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        pushURL = url
        status.lastReport = nil
        localChecker.reloadSettings()
        if helperState == .running { helper.settingsChanged() }
    }

    // MARK: - Logs

    private static let consoleApp = URL(fileURLWithPath: "/System/Applications/Utilities/Console.app")

    func openLogs() {
        guard let brew else {
            showBrewMissingAlert = true
            return
        }
        let config = TinyproxyConfig.load(prefix: brew.prefix)
        let configuration = NSWorkspace.OpenConfiguration()

        // With `Syslog On` tinyproxy logs to the unified log, which Console shows directly.
        guard !config.usesSyslog else {
            NSWorkspace.shared.openApplication(at: Self.consoleApp, configuration: configuration)
            return
        }

        let logFile = config.logFile
        guard FileManager.default.fileExists(atPath: logFile.path) else {
            errorMessage = "No log file at \(logFile.path) yet. tinyproxy creates it the first time it starts."
            return
        }
        NSWorkspace.shared.open([logFile], withApplicationAt: Self.consoleApp, configuration: configuration)
    }
}

/// The few settings we need from tinyproxy.conf.
struct TinyproxyConfig {
    var logFile: URL
    var usesSyslog = false

    static func load(prefix: URL) -> TinyproxyConfig {
        var config = TinyproxyConfig(logFile: prefix.appendingPathComponent("var/log/tinyproxy/tinyproxy.log"))
        let file = prefix.appendingPathComponent("etc/tinyproxy/tinyproxy.conf")
        guard let contents = try? String(contentsOf: file, encoding: .utf8) else { return config }

        for line in contents.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.hasPrefix("#") else { continue }
            let parts = trimmed.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard parts.count == 2 else { continue }
            let value = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "\" \t"))
            switch parts[0].lowercased() {
            case "logfile": config.logFile = URL(fileURLWithPath: value)
            case "syslog": config.usesSyslog = value.lowercased() == "on"
            default: break
            }
        }
        return config
    }
}
