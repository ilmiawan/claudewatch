import Foundation
import Combine
import AppKit
import ClaudeUsageBarCore

/// Central app coordinator. Owns auth state, the usage service, polling timer, and
/// the in-memory cache of last-known usage data (FR-3.4). Views observe this object;
/// it is the single source of truth injected via `.environmentObject`.
@MainActor
final class AppModel: ObservableObject {

    // MARK: - Published state consumed by views

    /// Current auth state — drives whether the dropdown shows "Sign in" or usage data.
    @Published private(set) var authState: AuthState = .signedOut

    /// Last-known usage snapshot (FR-3.4: in-memory cache). Retained across failed
    /// refreshes so the UI never goes blank — only marked `isStale` when a refresh fails.
    @Published private(set) var lastSnapshot: UsageSnapshot?

    /// True when `lastSnapshot` is older than the current polling interval's worth of
    /// trust, i.e. the most recent refresh attempt failed and we're showing cached data.
    /// FR-1.5/FR-3.4: never presented identically to a fresh value — see `StalenessPresenter`
    /// (the pure, harness-tested logic this flag feeds) and its use in `MenuBarLabelView`.
    @Published private(set) var isStale: Bool = false

    /// True while a refresh (manual or scheduled) is in flight.
    @Published private(set) var isRefreshing: Bool = false

    /// Human-readable status for the footer / error banner (nil when healthy).
    @Published private(set) var statusMessage: String?

    /// User-configurable polling interval. Persisted to UserDefaults (non-secret pref).
    @Published var pollingInterval: PollingInterval {
        didSet {
            PreferencesStore.shared.pollingInterval = pollingInterval
            restartPollingTimer()
        }
    }

    /// Launch-at-login toggle state, mirrors `SMAppService` registration (FR-6.1).
    @Published var launchAtLoginEnabled: Bool {
        didSet {
            guard launchAtLoginEnabled != oldValue else { return }
            LaunchAtLoginManager.shared.setEnabled(launchAtLoginEnabled)
        }
    }

    /// Which metric drives the menu bar label + color, and which dropdown section is
    /// emphasized — FR-1.3. Persisted to UserDefaults (non-secret pref).
    @Published var primaryMetric: PrimaryMetric {
        didSet {
            PreferencesStore.shared.primaryMetric = primaryMetric
        }
    }

    /// FR-1.4: when true, the menu bar shows only the (colored) icon — no percentage/countdown
    /// text. Persisted to UserDefaults (non-secret pref).
    @Published var iconOnlyMode: Bool {
        didSet {
            PreferencesStore.shared.iconOnlyMode = iconOnlyMode
        }
    }

    /// FR-4.1/4.2/4.4: thresholds, per-metric toggles, reset-notification opt-in. Persisted to
    /// UserDefaults. Editing this in Preferences does NOT retroactively re-fire notifications
    /// for thresholds already crossed in the current window — it only changes what triggers
    /// going forward, which matches FR-4.3's "no repeats" intent (a user raising a threshold
    /// they already crossed shouldn't immediately get spammed).
    @Published var notificationSettings: NotificationSettings {
        didSet {
            PreferencesStore.shared.notificationSettings = notificationSettings
        }
    }

    // MARK: - Dependencies

    private let usageService: UsageService
    private let keychainStore: KeychainStore
    private let notificationService: NotificationService
    private var pollingTimer: Timer?
    private var wakeObserver: NSObjectProtocol?

    /// Per-metric FR-4.3 dedup state — see `NotificationDedupEngine`. Deliberately in-memory
    /// only (not persisted): polls repeat every 1-30 minutes per `PollingInterval`, so at most
    /// one already-fired notification could theoretically re-fire immediately after a relaunch
    /// (a rare event — sign-out/quit/crash), versus the added complexity + extra UserDefaults
    /// writes on every single poll that persisting this per-refresh would cost. Traded off
    /// explicitly in favor of simplicity; see increment report for the full justification.
    private var dedupState: [PrimaryMetric: NotificationDedupEngine.MetricState] = [:]

    /// FR-3.3: consecutive refresh-failure count driving `BackoffSchedule`. Incremented on
    /// generic network/decoding failures (the transient, "worth backing off" failure modes);
    /// deliberately NOT incremented for `.unauthorized` (an auth problem, not a transient one —
    /// backing off wouldn't help and the user is already prompted to sign in again) or for
    /// `.rateLimited`/`.circuitOpen` (the harder 429 `CircuitBreaker` already governs those with
    /// its own fixed >=30-minute cooldown; stacking a second growing delay on top would just be
    /// confusing without changing behavior, since the breaker's cooldown already exceeds
    /// anything this schedule would produce). Reset to 0 on any successful fetch.
    private var consecutiveFailureCount: Int = 0

    // MARK: - Init

    init(usageService: UsageService = UsageService(),
         keychainStore: KeychainStore = KeychainStore(),
         notificationService: NotificationService? = nil) {
        self.usageService = usageService
        self.keychainStore = keychainStore
        // Resolved here (inside the @MainActor-isolated init body) rather than as a default
        // parameter value — a default-parameter expression is evaluated in a nonisolated
        // context, so `NotificationService.shared` (itself @MainActor) can't be referenced
        // there under Swift 6 strict concurrency.
        self.notificationService = notificationService ?? .shared
        self.pollingInterval = PreferencesStore.shared.pollingInterval
        self.launchAtLoginEnabled = LaunchAtLoginManager.shared.isEnabled
        self.primaryMetric = PreferencesStore.shared.primaryMetric
        self.iconOnlyMode = PreferencesStore.shared.iconOnlyMode
        self.notificationSettings = PreferencesStore.shared.notificationSettings

        restoreAuthState()
        observeWakeFromSleep()
        if authState == .signedIn {
            startPollingTimer()
            Task { await refresh() }
        }
    }

    deinit {
        pollingTimer?.invalidate()
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
    }

    // MARK: - Auth

    /// Checks Keychain for a persisted token on launch (FR-5.1: survives restart).
    private func restoreAuthState() {
        if let token = keychainStore.readToken(), !token.isExpired {
            authState = .signedIn
        } else if keychainStore.readToken() != nil {
            // Token exists but is expired — FR-5.2: must show "Sign in again", never fail silently.
            authState = .expired
        } else {
            authState = .signedOut
        }
    }

    /// Kicks off the real OAuth login flow (PKCE + loopback callback — see `AuthService`).
    func signIn() {
        // AuthService.beginLogin() drives the browser handoff + PKCE code exchange using
        // Claude Code's public OAuth client (no registration needed — see decisions.md
        // "OAuth Client 'Registration' Blocker RESOLVED"), then calls `completeSignIn(with:)`
        // below on success. The live sign-in round-trip is Muslim's verification step (item #2).
        AuthService.shared.beginLogin { [weak self] result in
            guard let self else { return }
            Task { @MainActor in
                switch result {
                case .success(let token):
                    self.completeSignIn(with: token)
                case .failure(let error):
                    self.statusMessage = "Sign-in failed: \(error.localizedDescription)"
                }
            }
        }
    }

    private func completeSignIn(with token: OAuthToken) {
        keychainStore.saveToken(token)
        authState = .signedIn
        statusMessage = nil
        startPollingTimer()
        Task { await refresh() }
    }

    /// Sign out clears Keychain + in-memory cache (FR-5.3).
    func signOut() {
        keychainStore.clearToken()
        authState = .signedOut
        lastSnapshot = nil
        isStale = false
        statusMessage = nil
        dedupState = [:]
        stopPollingTimer()
    }

    // MARK: - Refresh / polling

    /// Manual refresh entry point (footer button, and dropdown-open per FR-3.2).
    func refresh() async {
        guard authState == .signedIn else { return }
        guard var token = keychainStore.readToken() else {
            authState = .expired
            return
        }
        if token.isExpired {
            // Attempt a silent refresh before giving up and showing "Sign in again" —
            // an expired access token with a still-valid refresh token shouldn't force
            // a full re-login (FR-5.2 only requires the prompt when refresh itself fails).
            guard let refreshed = await attemptSilentRefresh(token) else {
                authState = .expired
                statusMessage = "Session expired — please sign in again."
                return
            }
            token = refreshed
        }

        isRefreshing = true
        defer { isRefreshing = false }

        do {
            let snapshot = try await usageService.fetchUsage(token: token)
            lastSnapshot = snapshot
            isStale = false
            statusMessage = nil
            await evaluateNotifications(for: snapshot)
            // Success: clear the backoff — FR-3.3 only slows down repeated failures, it never
            // permanently degrades the cadence once the endpoint is healthy again. The timer
            // itself (not this method) is what re-reads `consecutiveFailureCount` on its next
            // scheduling pass — see `startPollingTimer()` — so a manual refresh (dropdown open,
            // footer button, wake-from-sleep) succeeding merely clears the counter here without
            // touching the timer directly; the next scheduled tick naturally uses the shorter,
            // healthy interval once it fires.
            consecutiveFailureCount = 0
        } catch let error as UsageServiceError {
            handleRefreshError(error)
        } catch {
            isStale = (lastSnapshot != nil)
            statusMessage = "Refresh failed: \(error.localizedDescription)"
            consecutiveFailureCount += 1
        }
    }

    /// Wraps `AuthService.refreshToken`'s completion-handler API in async/await and persists
    /// the rotated refresh token to Keychain on success. Returns nil on any failure so the
    /// caller can fall back to the `.expired` state.
    private func attemptSilentRefresh(_ token: OAuthToken) async -> OAuthToken? {
        await withCheckedContinuation { continuation in
            AuthService.shared.refreshToken(token) { result in
                switch result {
                case .success(let newToken):
                    self.keychainStore.saveToken(newToken)
                    continuation.resume(returning: newToken)
                case .failure:
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    // MARK: - Notifications (FR-4.1/4.2/4.3/4.4)

    /// Runs `NotificationDedupEngine` for every metric present in the new snapshot, posts any
    /// newly-crossed-threshold or reset notifications via `NotificationService`, and stores the
    /// updated dedup state back into `dedupState`. Skips metrics the user has toggled off
    /// (FR-4.2) entirely — a disabled metric's dedup state isn't even updated, so re-enabling
    /// it later starts fresh against the snapshot at that time rather than replaying history.
    private func evaluateNotifications(for snapshot: UsageSnapshot) async {
        for metric in PrimaryMetric.allCases {
            guard notificationSettings.isEnabled(for: metric) else { continue }
            guard let window = metric.window(in: snapshot) else { continue }

            let previous = dedupState[metric] ?? NotificationDedupEngine.MetricState()
            let (evaluation, newState) = NotificationDedupEngine.evaluate(
                percentage: window.usedPercentage,
                resetsAt: window.resetsAt,
                thresholds: notificationSettings.thresholds,
                previous: previous
            )
            dedupState[metric] = newState

            for threshold in evaluation.crossedThresholds {
                await notificationService.post(
                    title: "Claude \(metric.label)",
                    body: "\(threshold)% of your \(metric.label) limit used."
                )
            }

            if evaluation.didReset && notificationSettings.resetNotificationEnabled {
                await notificationService.post(
                    title: "Claude \(metric.label)",
                    body: "\(metric.label) usage has reset to 0%."
                )
            }
        }
    }

    private func handleRefreshError(_ error: UsageServiceError) {
        switch error {
        case .rateLimited(let cooldownUntil):
            // HTTP 429 circuit breaker — stop polling until cooldown elapses. This is the
            // harder, server-told-us-so cooldown (see `CircuitBreaker`); FR-3.3's growing
            // backoff schedule deliberately does not also apply here (see
            // `consecutiveFailureCount`'s doc comment).
            usageService.circuitBreaker.trip(until: cooldownUntil)
            isStale = (lastSnapshot != nil)
            statusMessage = "Rate limited by Anthropic — paused until \(cooldownUntil.formatted(date: .omitted, time: .shortened))."
        case .unauthorized:
            authState = .expired
            statusMessage = "Session expired — please sign in again."
        case .circuitOpen(let until):
            isStale = (lastSnapshot != nil)
            statusMessage = "Paused after rate limit until \(until.formatted(date: .omitted, time: .shortened))."
        case .network(let underlying):
            isStale = (lastSnapshot != nil)
            statusMessage = "Network error: \(underlying.localizedDescription)"
            consecutiveFailureCount += 1
        case .decoding(let underlying):
            isStale = (lastSnapshot != nil)
            statusMessage = "Unexpected response shape: \(underlying.localizedDescription)"
            consecutiveFailureCount += 1
        }
    }

    // MARK: - Timer management

    /// Schedules the next poll at `BackoffSchedule.interval(baseInterval:consecutiveFailures:)`
    /// — the user's configured `pollingInterval` when healthy (failure count 0), widening
    /// automatically after repeated failures (FR-3.3) and settling back to normal cadence once
    /// a refresh succeeds again (`refresh()` clears `consecutiveFailureCount` on success; the
    /// very next tick then reads 0 and reschedules at the base interval).
    ///
    /// Deliberately a self-rescheduling one-shot timer (`repeats: false`, re-armed at the end
    /// of each fire) rather than a fixed `repeats: true` timer: the wait time can change from
    /// one tick to the next (e.g. 3 failures in a row, then recovery), and only a one-shot timer
    /// re-read on every fire can reflect that — a fixed-repeat timer's interval is locked in at
    /// creation. Manual refreshes (dropdown open, footer button, wake-from-sleep) do NOT touch
    /// this timer at all; they only ever affect `consecutiveFailureCount`, which this timer
    /// picks up passively on its own next scheduled fire.
    private func startPollingTimer() {
        stopPollingTimer()
        let interval = BackoffSchedule.interval(
            baseInterval: pollingInterval.seconds,
            consecutiveFailures: consecutiveFailureCount
        )
        pollingTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                await self.refresh()
                self.startPollingTimer()
            }
        }
    }

    private func restartPollingTimer() {
        guard authState == .signedIn else { return }
        startPollingTimer()
    }

    private func stopPollingTimer() {
        pollingTimer?.invalidate()
        pollingTimer = nil
    }

    // MARK: - Wake-from-sleep refresh (FR-3.2)

    private func observeWakeFromSleep() {
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
    }

    // MARK: - Convenience for UI

    /// Opens the full claude.ai usage settings panel in the default browser (FR-2.4).
    func openUsageSettings() {
        if let url = URL(string: "https://claude.ai/settings/usage") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Resolves the user's chosen primary metric (FR-1.3) against the current snapshot, with
    /// a graceful fallback to the session window if the chosen metric isn't present in this
    /// account's payload (e.g. Fable/credits absent — see `UsageSnapshot` docs). Returns `nil`
    /// only when there's no snapshot at all yet.
    var primaryWindow: UsageWindow? {
        guard let snapshot = lastSnapshot else { return nil }
        return primaryMetric.window(in: snapshot) ?? snapshot.session
    }

    // MARK: - Reset to defaults (FR-6.3)

    /// Restores every Phase 2 preference to its documented default: refresh interval, primary
    /// metric, icon-only mode, notification thresholds, per-metric notification toggles, and
    /// the reset-notification toggle. Deliberately scoped to exactly these — the FR-6.3 gate
    /// check ("all prefs return to documented defaults") is about the Phase 2 preference set,
    /// not launch-at-login (a Phase 1/FR-6.1 system-registration toggle, not a "preference
    /// value" in the same sense, and not something a user resetting notification/display prefs
    /// would expect to silently flip their login-item registration) or the signed-in account
    /// itself. Each assignment goes through its existing `didSet`, so this automatically
    /// persists via `PreferencesStore` and restarts the polling timer at the default interval —
    /// no separate persistence code needed here.
    func resetPreferencesToDefaults() {
        pollingInterval = .default
        primaryMetric = .default
        iconOnlyMode = false
        notificationSettings = .default
    }
}
