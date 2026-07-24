import SwiftUI
import AppKit

/// The dropdown shown when the menu bar item is clicked. Mirrors Settings → Usage:
/// four sections (session, weekly-all, Fable, credits) + footer — FR-2.1 through FR-2.4.
struct DropdownView: View {
    @EnvironmentObject private var appModel: AppModel

    var body: some View {
        Group {
            switch appModel.authState {
            case .signedOut:
                SignedOutView()
            case .expired:
                ExpiredAuthView()
            case .signedIn:
                signedInContent
            }
        }
        .frame(width: 300)
        .padding(12)
        // FR-3.2: refresh fires on dropdown open (in addition to interval + wake-from-sleep).
        .task {
            await appModel.refresh()
        }
    }

    fileprivate static func currencyText(_ amount: Double) -> String {
        String(format: "$%.2f", amount)
    }

    @ViewBuilder
    private var signedInContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let message = appModel.statusMessage {
                StatusBanner(message: message, isStale: appModel.isStale)
            }

            if let snapshot = appModel.lastSnapshot {
                UsageRowView(
                    title: "Session (5h)",
                    usedPercentage: snapshot.session.usedPercentage,
                    resetsAt: snapshot.session.resetsAt,
                    isEmphasized: appModel.primaryMetric == .session
                )

                Divider()

                UsageRowView(
                    title: "Weekly (all models)",
                    usedPercentage: snapshot.weekly.usedPercentage,
                    resetsAt: snapshot.weekly.resetsAt,
                    isEmphasized: appModel.primaryMetric == .weeklyAll
                )

                if !snapshot.weeklyByModel.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(snapshot.weeklyByModel) { model in
                            UsageRowView(
                                title: model.modelName,
                                usedPercentage: model.usedPercentage,
                                resetsAt: model.resetsAt
                            )
                        }
                    }
                    .padding(.leading, 8)
                }

                Divider()

                if let fable = snapshot.fable {
                    UsageRowView(
                        title: "Fable",
                        usedPercentage: fable.usedPercentage,
                        resetsAt: fable.resetsAt,
                        isEmphasized: appModel.primaryMetric == .fable
                    )
                } else {
                    UsageRowUnavailableView(
                        title: "Fable",
                        reason: "Not present in this response's limits[] (see live-usage-payload.md)"
                    )
                }

                Divider()

                if let credits = snapshot.credits {
                    UsageRowView(
                        title: "Credits",
                        usedPercentage: credits.usedPercentage,
                        resetsAt: nil,
                        detailText: "\(Self.currencyText(credits.usedDollars)) / \(Self.currencyText(credits.capDollars)) cap",
                        isEmphasized: appModel.primaryMetric == .credits
                    )
                } else {
                    UsageRowUnavailableView(
                        title: "Credits",
                        reason: "Not present in this response's spend/extra_usage (see live-usage-payload.md)"
                    )
                }
            } else if appModel.isRefreshing {
                ProgressView("Loading usage…")
                    .frame(maxWidth: .infinity)
            } else {
                Text("No data yet.")
                    .foregroundStyle(.secondary)
            }

            Divider()

            FooterView()
        }
    }
}

/// Non-blocking banner for stale/error states — basic marker only (FR-3.4); the richer
/// staleness/backoff UI is explicitly deferred to Phase 2.
private struct StatusBanner: View {
    let message: String
    let isStale: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: isStale ? "exclamationmark.triangle" : "info.circle")
                .foregroundStyle(isStale ? .orange : .secondary)
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
    }
}

/// FR-2.4: last-updated timestamp, manual refresh, Open Usage Settings, Preferences, Quit.
private struct FooterView: View {
    @EnvironmentObject private var appModel: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(lastUpdatedText)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    Task { await appModel.refresh() }
                } label: {
                    if appModel.isRefreshing {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .buttonStyle(.plain)
                .disabled(appModel.isRefreshing)
            }

            HStack {
                Button("Open Usage Settings") {
                    appModel.openUsageSettings()
                }
                .buttonStyle(.link)
                .font(.system(size: 11))
                Spacer()
            }

            HStack {
                PreferencesButton()
                Spacer()
                Button("Sign Out") {
                    appModel.signOut()
                }
                Spacer()
                Button("Quit") {
                    NSApplication.shared.terminate(nil)
                }
            }
            .font(.system(size: 11))
        }
    }

    private var lastUpdatedText: String {
        guard let fetchedAt = appModel.lastSnapshot?.fetchedAt else {
            return "Not yet updated"
        }
        return "Updated \(fetchedAt.formatted(.relative(presentation: .named)))"
    }
}

/// "Preferences…" button that opens the SwiftUI `Settings` scene. Split into its own view so
/// the `@Environment(\.openSettings)` action (macOS 14+) can be declared on a macOS-14-gated
/// struct, while the app itself keeps its macOS 13 deployment floor (macOS 13 uses the legacy
/// AppKit selector fallback). On macOS 26 the old `showSettingsWindow:` selector does not fire
/// for an `LSUIElement` agent app, which is the bug this replaces.
private struct PreferencesButton: View {
    var body: some View {
        if #available(macOS 14, *) {
            ModernPreferencesButton()
        } else {
            Button("Preferences…") {
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
                Self.bringSettingsWindowToFront()
            }
        }
    }

    /// Brings the app and its Settings window to the front. Essential for an `LSUIElement`
    /// agent app: it isn't a normal foreground app, so a freshly opened Settings window can
    /// land behind other windows or without focus — which reads to the user as "nothing
    /// happened". Runs on the next runloop tick so the window exists before we raise it.
    static func bringSettingsWindowToFront() {
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            if let settingsWindow = NSApp.windows.first(where: { window in
                let name = window.frameAutosaveName
                return name.contains("Settings") || name.contains("Preferences")
            }) {
                settingsWindow.makeKeyAndOrderFront(nil)
            }
        }
    }
}

@available(macOS 14, *)
private struct ModernPreferencesButton: View {
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button("Preferences…") {
            openSettings()
            PreferencesButton.bringSettingsWindowToFront()
        }
    }
}

private struct SignedOutView: View {
    @EnvironmentObject private var appModel: AppModel

    var body: some View {
        VStack(spacing: 12) {
            Text("Sign in to see your Claude usage")
                .font(.system(size: 13, weight: .medium))
            Button("Sign In") {
                appModel.signIn()
            }
            .buttonStyle(.borderedProminent)

            if let message = appModel.statusMessage {
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }
}

/// FR-5.2: expired/invalid token must show a clear "Sign in again" state, never fail silently.
private struct ExpiredAuthView: View {
    @EnvironmentObject private var appModel: AppModel

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.system(size: 20))
            Text("Your session has expired")
                .font(.system(size: 13, weight: .medium))
            Button("Sign In Again") {
                appModel.signIn()
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }
}
