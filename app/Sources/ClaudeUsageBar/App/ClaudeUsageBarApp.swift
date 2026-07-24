import SwiftUI

/// App entry point. Renders a single `MenuBarExtra` scene — this is a menu-bar-only
/// "agent" app (see Info.plist `LSUIElement = true`): no Dock icon, no regular window.
///
/// FR-1.1: menu bar shows icon + session usage percentage (`five_hour.utilization`).
@main
struct ClaudeUsageBarApp: App {

    /// Single shared instance driving polling, auth state, and cached usage data.
    /// Owned at the App level so both the menu bar label and the dropdown observe
    /// the same source of truth.
    @StateObject private var appModel = AppModel()

    var body: some Scene {
        MenuBarExtra {
            DropdownView()
                .environmentObject(appModel)
        } label: {
            MenuBarLabelView()
                .environmentObject(appModel)
        }
        .menuBarExtraStyle(.window) // .window (not .menu) so SwiftUI controls (progress bars, buttons) render correctly.

        Settings {
            PreferencesView()
                .environmentObject(appModel)
        }
    }
}
