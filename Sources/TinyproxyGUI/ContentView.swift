import SwiftUI
import TinyproxyCore

struct ContentView: View {
    @EnvironmentObject private var monitor: TinyproxyMonitor

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                header
                if monitor.status.brewAvailable {
                    details
                } else {
                    brewMissing
                }
                actions
            }
            .padding(20)

            Divider()

            footer
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
        }
        .frame(width: 340)
        .alert("Homebrew is not installed", isPresented: $monitor.showBrewMissingAlert) {
            Button("Open brew.sh") { monitor.openBrewWebsite() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This app uses Homebrew to install and manage tinyproxy. Visit https://brew.sh/ for installation instructions.")
        }
        .alert("tinyproxy is not installed", isPresented: $monitor.showInstallPrompt) {
            Button("Install") { Task { await monitor.install() } }
            Button("Not Now", role: .cancel) {}
        } message: {
            Text("Do you want to install it now with Homebrew (`brew install tinyproxy`)?")
        }
        .alert("Something went wrong", isPresented: Binding(
            get: { monitor.errorMessage != nil },
            set: { if !$0 { monitor.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(monitor.errorMessage ?? "")
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(statusColor)
                .frame(width: 14, height: 14)
                .shadow(color: statusColor.opacity(0.6), radius: 3)
            Text("tinyproxy")
                .font(.title2.weight(.semibold))
            Spacer()
            Text(statusText)
                .font(.headline)
                .foregroundStyle(.secondary)
        }
    }

    private var details: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
            GridRow {
                Text("Version").foregroundStyle(.secondary)
                Text(monitor.status.version ?? "—").textSelection(.enabled)
            }
            GridRow {
                Text("Updates").foregroundStyle(.secondary)
                updatesText
            }
            if let pid = monitor.status.pid {
                GridRow {
                    Text("PID").foregroundStyle(.secondary)
                    Text(String(pid)).textSelection(.enabled)
                }
            } else if monitor.status.installed == true, let code = monitor.status.lastExitCode, code != 0 {
                GridRow {
                    Text("Last exit").foregroundStyle(.secondary)
                    Text("code \(code)").foregroundStyle(.red)
                }
            }
            if monitor.status.running, let startsAt = monitor.status.startsAt {
                GridRow {
                    Text("Starts").foregroundStyle(.secondary)
                    switch startsAt {
                    case .boot: Text("When the Mac starts")
                    case .login:
                        Text("At login")
                            .help("To start tinyproxy with the Mac instead, stop it and start it again.")
                    }
                }
            }
            if monitor.helperState != .notInstalled {
                GridRow {
                    Text("Helper").foregroundStyle(.secondary)
                    helperText
                }
            }
            if monitor.pushURL != nil {
                GridRow {
                    Text("Reporting").foregroundStyle(.secondary)
                    reportingText
                }
            }
        }
    }

    @ViewBuilder
    private var helperText: some View {
        switch monitor.helperState {
        case .notInstalled: EmptyView()
        case .connecting: Text("Connecting…").foregroundStyle(.secondary)
        case .notResponding:
            Text("Not responding").foregroundStyle(.red)
                .help("The app is doing the checks itself. Try reinstalling the helper from the Tinyproxy menu.")
        case .running:
            if monitor.helperOutdated {
                Text("Running, update available").foregroundStyle(.orange)
                    .help("Choose Update Helper… in the Tinyproxy menu.")
            } else {
                Text("Running")
            }
        }
    }

    /// Status of the StatusCake pushes.
    @ViewBuilder
    private var reportingText: some View {
        if let report = monitor.status.lastReport, let error = report.error {
            Text("Failed: \(error)")
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
                .help("Last attempt: \(report.date.formatted(date: .omitted, time: .standard))")
        } else if !monitor.status.running {
            Text("Paused while stopped").foregroundStyle(.orange)
        } else if let report = monitor.status.lastReport {
            Text("Sent at \(report.date.formatted(date: .omitted, time: .standard))")
        } else {
            Text("Waiting for first check…").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var updatesText: some View {
        if monitor.status.installed != true {
            Text("—")
        } else if monitor.status.outdated {
            Text("Update available (\(monitor.status.latestVersion ?? "?"))").foregroundStyle(.orange)
        } else {
            Text("Up to date").foregroundStyle(.green)
        }
    }

    private var brewMissing: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Homebrew was not found on this Mac.")
            Link("Install instructions at brew.sh", destination: TinyproxyMonitor.brewWebsite)
        }
    }

    @ViewBuilder
    private var actions: some View {
        HStack {
            if let message = monitor.busyMessage {
                Text(message).foregroundStyle(.secondary)
            } else if monitor.status.outdated {
                Button("Upgrade") { Task { await monitor.upgrade() } }
            }
            Spacer()
            // Always laid out so showing it doesn't shift the button.
            ProgressView()
                .controlSize(.small)
                .opacity(monitor.isBusy ? 1 : 0)
            if monitor.status.installed == false {
                Button("Install tinyproxy") { Task { await monitor.install() } }
                    .disabled(!monitor.status.brewAvailable || monitor.isBusy)
            } else {
                Button {
                    Task { await monitor.toggleService() }
                } label: {
                    Text(monitor.status.running ? "Stop" : "Start").frame(minWidth: 44)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(monitor.status.installed != true || monitor.isBusy)
            }
        }
        .frame(minHeight: 24)
    }

    private var footer: some View {
        HStack {
            if let lastCheck = monitor.status.lastCheck {
                Text("Last check: \(lastCheck.formatted(date: .abbreviated, time: .standard))")
            } else {
                Text("Checking…")
            }
            Spacer()
            Button {
                Task { await monitor.refresh() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .help("Check now")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private var statusColor: Color {
        guard monitor.status.brewAvailable, monitor.status.installed == true else { return .gray }
        return monitor.status.running ? .green : .red
    }

    private var statusText: String {
        if !monitor.status.brewAvailable { return "Unavailable" }
        switch monitor.status.installed {
        case nil: return "Checking…"
        case false?: return "Not installed"
        case true?: return monitor.status.running ? "Running" : "Stopped"
        }
    }
}
