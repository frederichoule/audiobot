import AppKit
import AudioBotCore
import os
import SwiftUI

let appLog = Logger(subsystem: "com.audiobot.app", category: "app")

/// Menu bar app: an icon that shows whether a meeting is being recorded, a menu to start and stop,
/// and one window for the meetings (compact while recording).
@main
struct AudioBotApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private let app = AppController.shared

    init() {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            MenuBarCheck.logStatusItem()
        }
    }

    var body: some Scene {
        MenuBarExtra {
            MenuView(app: app)
        } label: {
            MenuBarLabel(recorder: app.recorder)
        }
        .menuBarExtraStyle(.menu)

        Settings {
            SettingsView(recorder: app.recorder, library: app.library)
        }
    }
}

/// Logs where the menu bar icon is (`log show --predicate 'subsystem == "com.audiobot.app"'`).
/// On a MacBook with a notch, icons that don't fit to the right of the notch are hidden, and a new
/// app's icon is the first to go. `visible` is only a hint: on macOS 27 it can say true for an item
/// that sits under the clock.
enum MenuBarCheck {
    @MainActor static func logStatusItem() {
        let windows = NSApp.windows.filter { String(describing: type(of: $0)).contains("StatusBar") }
        if windows.isEmpty {
            appLog.error("No menu bar item window found")
        }
        for window in windows {
            let visible = window.occlusionState.contains(.visible)
            appLog.notice("""
                menu bar item: \(String(describing: type(of: window)), privacy: .public) \
                frame=\(NSStringFromRect(window.frame), privacy: .public) \
                screen=\(window.screen?.localizedName ?? "none", privacy: .public) visible=\(visible, privacy: .public)
                """)
        }
    }
}
