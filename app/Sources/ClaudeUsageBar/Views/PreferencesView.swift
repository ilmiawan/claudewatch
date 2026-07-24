import SwiftUI

/// Preferences window (opened via the dropdown footer's "Preferences…" button, and/or the
/// standard macOS App menu / Cmd-, since it's wired as a SwiftUI `Settings` scene).
/// FR-3.1 (interval picker) + FR-6.1 (launch-at-login toggle).
struct PreferencesView: View {
    @EnvironmentObject private var appModel: AppModel

    var body: some View {
        Form {
            Section("Refresh") {
                Picker("Refresh interval", selection: $appModel.pollingInterval) {
                    ForEach(PollingInterval.allCases) { interval in
                        Text(interval.label).tag(interval)
                    }
                }
                .pickerStyle(.radioGroup)

                Text("Minimum is 1 minute to avoid triggering Anthropic's rate limits on the usage endpoint.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            Section("Startup") {
                Toggle("Launch at login", isOn: $appModel.launchAtLoginEnabled)
            }

            Section("Account") {
                HStack {
                    Text("Status:")
                    Text(authStatusText)
                        .foregroundStyle(.secondary)
                }
                if appModel.authState != .signedOut {
                    Button("Sign Out") {
                        appModel.signOut()
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 360)
    }

    private var authStatusText: String {
        switch appModel.authState {
        case .signedOut: return "Signed out"
        case .signedIn: return "Signed in"
        case .expired: return "Session expired"
        }
    }
}
