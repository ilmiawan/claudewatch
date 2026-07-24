import Foundation
import ServiceManagement

/// Wraps `SMAppService` (macOS 13+ native launch-at-login API) — FR-6.1.
///
/// Note: `SMAppService.mainApp` registers the app bundle itself as a login item. This only
/// works correctly once the app is built and code-signed as a proper `.app` bundle (i.e.
/// after Muslim completes the Xcode packaging step described in the README) — it cannot be
/// exercised via `swift run` from an unsigned SwiftPM build. The API call is correct; the
/// verification (does it actually toggle in System Settings → General → Login Items) needs
/// Muslim's Xcode build.
final class LaunchAtLoginManager {
    static let shared = LaunchAtLoginManager()

    private init() {}

    var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    func setEnabled(_ enabled: Bool) {
        do {
            if enabled {
                if SMAppService.mainApp.status != .enabled {
                    try SMAppService.mainApp.register()
                }
            } else {
                if SMAppService.mainApp.status == .enabled {
                    try SMAppService.mainApp.unregister()
                }
            }
        } catch {
            // Non-fatal: surface via NSLog since this isn't on the critical usage-data path.
            // A real implementation might bubble this into AppModel.statusMessage instead.
            NSLog("LaunchAtLoginManager: failed to \(enabled ? "register" : "unregister"): \(error)")
        }
    }
}
