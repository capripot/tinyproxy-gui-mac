import Foundation

/// The result of the latest check.
package struct StatusSnapshot: Codable, Equatable, Sendable {
    package var brewAvailable = true
    package var installed: Bool?
    package var running = false
    package var pid: Int32?
    package var lastExitCode: Int?
    package var startsAt: StartTime?
    package var version: String?
    package var latestVersion: String?
    package var outdated = false
    package var lastCheck: Date?
    package var error: String?
    package var lastReport: StatusReport?

    package init() {}
}

package struct StatusReport: Codable, Equatable, Sendable {
    package let date: Date
    /// nil when StatusCake accepted the push.
    package let error: String?
}

/// Checks tinyproxy and reports to StatusCake. Runs in the helper when it's installed, otherwise in the app.
@MainActor
package final class StatusChecker {
    package static let pollInterval: TimeInterval = 60

    package private(set) var snapshot = StatusSnapshot() {
        didSet { if snapshot != oldValue { onChange?(snapshot) } }
    }
    package var onChange: ((StatusSnapshot) -> Void)?

    private var pushURL: URL?
    private var isStarted = false
    private var refreshTask: Task<Void, Never>?
    private var nextRefreshTask: Task<Void, Never>?
    private var pollTimer: Timer?
    private var exitSource: DispatchSourceProcess?
    private var watchedPid: Int32?
    private var folderSources: [DispatchSourceFileSystemObject] = []
    private var debounceTask: Task<Void, Never>?
    private var isPushing = false
    private var reportingActivity: NSObjectProtocol?

    package init() {}

    package func start() {
        guard !isStarted else { return }
        isStarted = true
        pushURL = Settings.load().pushURL
        updateReportingActivity()
        // Fallback poll. Process exits and service changes are picked up immediately by the watchers.
        pollTimer = Timer.scheduledTimer(withTimeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
        // Starting and stopping the service adds or removes its plist in one of these,
        // so this catches changes made from a terminal too.
        folderSources = [TinyproxyService.agentsFolder, TinyproxyService.daemonsFolder].compactMap(watch)
        Task { await refresh() }
    }

    package func stop() {
        guard isStarted else { return }
        isStarted = false
        pollTimer?.invalidate()
        pollTimer = nil
        folderSources.forEach { $0.cancel() }
        folderSources = []
        debounceTask?.cancel()
        watchProcessExit(pid: nil)
        updateReportingActivity()
    }

    package func reloadSettings() {
        guard isStarted else { return }
        let url = Settings.load().pushURL
        guard url != pushURL else { return }
        pushURL = url
        snapshot.lastReport = nil
        updateReportingActivity()
        // Check now, which pushes right away if tinyproxy is running.
        if url != nil { Task { await refresh() } }
    }

    // MARK: - Checks

    /// Returns once a check that began after this call is done. Overlapping calls share one follow-up check.
    package func refresh() async {
        if let nextRefreshTask { return await nextRefreshTask.value }
        if let current = refreshTask {
            let next = Task {
                await current.value
                nextRefreshTask = nil
                await runCheck()
            }
            nextRefreshTask = next
            return await next.value
        }
        await runCheck()
    }

    private func runCheck() async {
        let task = Task { await check() }
        refreshTask = task
        await task.value
        if refreshTask == task { refreshTask = nil }
    }

    private func check() async {
        var new = snapshot
        new.error = nil

        // Only a check that just found tinyproxy running counts as "up": after a failed check,
        // `running` still holds the previous result.
        var confirmedRunning = false
        if let brew = Brew.locate() {
            new.brewAvailable = true
            // The two lookups fail separately: right after boot `brew info` may have no network,
            // which mustn't keep us from reporting that tinyproxy is up.
            do {
                let info = try await brew.formulaInfo()
                new.installed = !info.installed.isEmpty
                new.version = info.installedVersion
                new.latestVersion = info.latestVersion
                new.outdated = info.outdated ?? false
            } catch {
                new.error = error.localizedDescription
            }
            do {
                let service = new.installed == false ? ServiceState() : try await TinyproxyService.state(brew: brew)
                new.running = service.running
                new.pid = service.pid
                new.lastExitCode = service.lastExitCode
                new.startsAt = service.startsAt
                confirmedRunning = service.running
            } catch {
                new.error = error.localizedDescription
            }
        } else {
            new.brewAvailable = false
            new.installed = nil
            new.running = false
            new.pid = nil
        }

        new.lastCheck = Date()
        // A push may have finished while the commands ran.
        new.lastReport = snapshot.lastReport
        snapshot = new
        guard isStarted else { return }
        watchProcessExit(pid: new.pid)
        if confirmedRunning { pushStatus() }
    }

    // MARK: - Watchers

    /// Notified by the kernel (kqueue) as soon as the tinyproxy process exits.
    private func watchProcessExit(pid: Int32?) {
        guard pid != watchedPid else { return }
        exitSource?.cancel()
        exitSource = nil
        watchedPid = pid
        guard let pid else { return }

        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        source.setEventHandler { [weak self] in
            Task { @MainActor in await self?.refresh() }
        }
        source.resume()
        exitSource = source
    }

    private func watch(folder: URL) -> DispatchSourceFileSystemObject? {
        let fd = open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return nil }

        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in
            Task { @MainActor in self?.scheduleDebouncedRefresh() }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        return source
    }

    private func scheduleDebouncedRefresh() {
        debounceTask?.cancel()
        debounceTask = Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            await refresh()
        }
    }

    // MARK: - Online status reporting

    private func pushStatus() {
        guard let url = pushURL, !isPushing else { return }
        isPushing = true
        Task {
            defer { isPushing = false }
            let report: StatusReport
            do {
                try await StatusCake.push(to: url)
                report = StatusReport(date: Date(), error: nil)
            } catch {
                report = StatusReport(date: Date(), error: error.localizedDescription)
            }
            // Ignore the result if the URL was changed while the push was in flight.
            if url == pushURL { snapshot.lastReport = report }
        }
    }

    /// App Nap can delay the once-a-minute check by minutes when the app is in the background,
    /// which StatusCake would see as tinyproxy being down. Opt out while reporting is on.
    private func updateReportingActivity() {
        let isReporting = isStarted && pushURL != nil
        if isReporting, reportingActivity == nil {
            reportingActivity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep,
                reason: "Reporting tinyproxy's status to StatusCake"
            )
        } else if !isReporting, let activity = reportingActivity {
            ProcessInfo.processInfo.endActivity(activity)
            reportingActivity = nil
        }
    }
}
