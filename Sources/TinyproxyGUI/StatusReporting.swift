import AppKit
import TinyproxyCore

/// The "Configure Online Status Reporting…" dialog. An AppKit alert rather than a SwiftUI sheet,
/// so it also works from the menu bar icon while the window is closed.
@MainActor
enum StatusReportingDialog {
    static let menuTitle = "Configure Online Status Reporting…"

    static func present(for monitor: TinyproxyMonitor) {
        NSApp.activate(ignoringOtherApps: true)
        var text = monitor.pushURL?.absoluteString ?? ""

        while true {
            let alert = NSAlert()
            alert.messageText = "Online Status Reporting"
            alert.informativeText = """
                Paste the Push URL of a StatusCake push test.

                Set the push test's period to at least 2 minutes.
                """
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 400, height: 24))
            field.placeholderString = "https://push.statuscake.com/?PK=…&TestID=…&time=0"
            field.stringValue = text
            alert.accessoryView = field
            alert.addButton(withTitle: "Save")
            alert.addButton(withTitle: "Cancel")
            if monitor.pushURL != nil {
                alert.addButton(withTitle: "Turn Off")
            }
            alert.window.initialFirstResponder = field

            switch alert.runModal() {
            case .alertFirstButtonReturn:
                text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if text.isEmpty {
                    monitor.setPushURL(nil)
                    return
                }
                if let url = StatusCake.validatedPushURL(text) {
                    monitor.setPushURL(url)
                    return
                }
                let error = NSAlert()
                error.alertStyle = .warning
                error.messageText = "That doesn't look like a StatusCake Push URL"
                error.informativeText = "Copy it from the push test's page in StatusCake. It starts with https:// and contains PK= and TestID=."
                error.runModal()
            case .alertThirdButtonReturn:
                monitor.setPushURL(nil)
                return
            default:
                return
            }
        }
    }
}
