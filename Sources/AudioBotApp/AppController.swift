import AppKit
import AudioBotCore
import SwiftUI

/// Owns the app's models and its one window, so the menu, the window and the app delegate share
/// them. Nothing in the models' `init` may touch `shared`: it isn't set yet at that point.
@MainActor
final class AppController {
    static let shared = AppController()

    let recorder = RecorderModel()
    let library = LibraryModel()
    let jobs = JobCenter()
    let player = PlayerModel()
    private var window: MainWindowController?

    private init() {}

    /// Shows the window. `uid`: the meeting to show. `list`: show or hide the meeting list (nil:
    /// leave it as it is).
    func showWindow(selecting uid: String? = nil, list: Bool? = nil) {
        if window == nil { window = MainWindowController(app: self) }
        if let uid { library.select(uid) }
        if let list { library.showList = list }
        window?.show()
    }

    var windowIsVisible: Bool { window?.isVisible ?? false }

    func applyWindowLevel() {
        window?.applyLevel()
    }

    func listVisibilityChanged(_ shown: Bool) {
        window?.listVisibilityChanged(shown)
    }

    /// Test-only launch arguments, to check the app without clicking (see README):
    /// `--show-meetings <folder name>` opens the window with the list on that meeting, and
    /// `--tab meeting|transcript|summary` picks the tab. `--show-settings general|people|languages|keys` opens
    /// Settings. `--record-for` is handled by the recorder.
    func handleLaunchArguments() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--show-settings") {
            let tab = i + 1 < args.count ? SettingsTab(rawValue: args[i + 1]) : nil
            (tab ?? .people).show()
        }
        guard let i = args.firstIndex(of: "--show-meetings") else { return }
        Task {
            await library.reload()
            let wanted = i + 1 < args.count ? args[i + 1] : nil
            let row = library.rows.first { $0.url.lastPathComponent == wanted } ?? library.rows.first
            showWindow(selecting: row?.uid, list: true)
            if let t = args.firstIndex(of: "--tab"), t + 1 < args.count,
               let tab = LibraryModel.Tab.allCases.first(where: { $0.argument == args[t + 1] }) {
                library.tab = tab
            }
        }
    }
}

/// Saves a recording in progress before the app quits, and asks before cutting a job short.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            AppController.shared.handleLaunchArguments()
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            let app = AppController.shared
            if !app.jobs.running.isEmpty {
                let alert = NSAlert()
                alert.messageText = "AudioBot is still working on a meeting"
                alert.informativeText = "Quitting stops it. What's already done is kept, and you can continue later."
                alert.addButton(withTitle: "Quit Anyway")
                alert.addButton(withTitle: "Cancel")
                guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
            }
            app.library.open?.flush()
            guard app.recorder.state != .idle else { return .terminateNow }
            Task {
                await app.recorder.stopBeforeQuit()
                sender.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
    }
}
