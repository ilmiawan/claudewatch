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
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                section("Refresh") {
                    Picker("Refresh interval", selection: $appModel.pollingInterval) {
                        ForEach(PollingInterval.allCases) { interval in
                            Text(interval.label).tag(interval)
                        }
                    }
                    .pickerStyle(.radioGroup)
                    .labelsHidden()

                    caption("Minimum is 1 minute to avoid triggering Anthropic's rate limits on the usage endpoint.")
                }

                section("Menu Bar") {
                    fieldLabel("Primary metric")
                    Picker("Primary metric", selection: $appModel.primaryMetric) {
                        ForEach(PrimaryMetric.allCases) { metric in
                            Text(metric.label).tag(metric)
                        }
                    }
                    .pickerStyle(.radioGroup)
                    .labelsHidden()

                    caption("Drives the menu bar percentage, color, and which section is highlighted in the dropdown.")

                    Toggle("Icon-only mode", isOn: $appModel.iconOnlyMode)
                        .padding(.top, 4)

                    caption("Hides the percentage and countdown text in the menu bar; the icon stays colored by usage.")
                }

                section("Notifications") {
                    fieldLabel("Thresholds (%)")
                    TextField("e.g. 80, 95, 100", text: $thresholdsText)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 220)
                        .onAppear { thresholdsText = displayText(for: appModel.notificationSettings.thresholds) }
                        .onSubmit(commitThresholds)

                    caption("Comma-separated percentages, 1–100. Notifies once per threshold per reset window.")

                    fieldLabel("Notify for these metrics")
                        .padding(.top, 4)
                    ForEach(PrimaryMetric.allCases) { metric in
                        Toggle(metric.label, isOn: metricToggleBinding(metric))
                    }

                    Divider()
                        .padding(.vertical, 4)

                    Toggle("Notify when a window resets to 0%", isOn: $appModel.notificationSettings.resetNotificationEnabled)

                    caption("Off by default — an extra \"back to 0%\" notification per window reset.")
                }

                section("Startup") {
                    Toggle("Launch at login", isOn: $appModel.launchAtLoginEnabled)
                }

                section("Reset") {
                    Button("Reset Preferences to Defaults") {
                        appModel.resetPreferencesToDefaults()
                        // The threshold text field caches its own `String` copy of
                        // `notificationSettings.thresholds` for free-form editing (see
                        // `thresholdsText`'s doc comment) — resync it now, otherwise it would
                        // keep showing the pre-reset text until the user happened to retype it.
                        thresholdsText = displayText(for: appModel.notificationSettings.thresholds)
                    }

                    caption("Restores refresh interval, primary metric, icon-only mode, notification thresholds, per-metric notification toggles, and the reset-notification toggle to their defaults. Does not sign you out or change launch-at-login.")
                }

                section("Account") {
                    HStack(spacing: 6) {
                        Text("Status:")
                        Text(authStatusText)
                            .foregroundStyle(.secondary)
                    }
                    if appModel.authState != .signedOut {
                        Button("Sign Out") {
                            appModel.signOut()
                        }
                        .padding(.top, 2)
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 460, height: 620)
    }

    // MARK: - Layout helpers
    //
    // Deliberately NOT using `Form`: on macOS its label column eats roughly half the width,
    // which squeezed the radio groups and clipped the caption text mid-sentence. A plain
    // left-aligned VStack with explicit section spacing keeps every control and every
    // caption full-width and readable.

    /// A titled block: bold header, hairline rule, then its content indented under it.
    @ViewBuilder
    private func section<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Secondary explanatory text under a control. Wraps freely instead of truncating.
    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Inline label for a control that has `labelsHidden()` or no built-in label.
    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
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
