import SwiftUI
import ClaudeUsageBarCore

/// Preferences window (opened via the dropdown footer's "Preferences…" button, and/or the
/// standard macOS App menu / Cmd-, since it's wired as a SwiftUI `Settings` scene).
/// FR-3.1 (interval picker) + FR-6.1 (launch-at-login toggle) + FR-6.2 (primary metric,
/// icon-only, notification thresholds/toggles/reset-opt-in — Increment 2 adds the
/// notification section below; reset-to-defaults (FR-6.3) remains Increment 3).
struct PreferencesView: View {
    @EnvironmentObject private var appModel: AppModel

    /// Raw text-field backing for the threshold editor — kept as a `String` so the user can
    /// freely type/edit ("80, 95, 100") without the field fighting them mid-edit; parsed +
    /// sanitized (`NotificationThresholds.sanitize`) on commit.
    @State private var thresholdsText: String = ""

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

            Section("Menu Bar") {
                Picker("Primary metric", selection: $appModel.primaryMetric) {
                    ForEach(PrimaryMetric.allCases) { metric in
                        Text(metric.label).tag(metric)
                    }
                }
                .pickerStyle(.radioGroup)

                Text("Drives the menu bar percentage, color, and which section is highlighted in the dropdown.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

                Toggle("Icon-only mode", isOn: $appModel.iconOnlyMode)

                Text("Hides the percentage and countdown text in the menu bar; the icon stays colored by usage.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            Section("Notifications") {
                Text("Thresholds (%)")
                    .font(.system(size: 12, weight: .medium))
                TextField("e.g. 80, 95, 100", text: $thresholdsText)
                    .onAppear { thresholdsText = displayText(for: appModel.notificationSettings.thresholds) }
                    .onSubmit(commitThresholds)

                Text("Comma-separated percentages, 1–100. Notifies once per threshold per reset window.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

                ForEach(PrimaryMetric.allCases) { metric in
                    Toggle(metric.label, isOn: metricToggleBinding(metric))
                }

                Divider()

                Toggle("Notify when a window resets to 0%", isOn: $appModel.notificationSettings.resetNotificationEnabled)
                Text("Off by default — an extra \"back to 0%\" notification per window reset.")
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

    /// Parses + sanitizes `thresholdsText` (comma-separated) and writes it back to
    /// `appModel.notificationSettings`, then re-renders the field with the canonicalized
    /// (sorted, deduped) form so the user sees exactly what was saved.
    private func commitThresholds() {
        let parsed = thresholdsText
            .split(separator: ",")
            .compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        let sanitized = NotificationThresholds.sanitize(parsed)
        appModel.notificationSettings.thresholds = sanitized
        thresholdsText = displayText(for: sanitized)
    }

    private func displayText(for thresholds: [NotificationThreshold]) -> String {
        thresholds.map(String.init).joined(separator: ", ")
    }

    private func metricToggleBinding(_ metric: PrimaryMetric) -> Binding<Bool> {
        Binding(
            get: { appModel.notificationSettings.isEnabled(for: metric) },
            set: { isOn in
                if isOn {
                    appModel.notificationSettings.enabledMetrics.insert(metric)
                } else {
                    appModel.notificationSettings.enabledMetrics.remove(metric)
                }
            }
        )
    }
}
