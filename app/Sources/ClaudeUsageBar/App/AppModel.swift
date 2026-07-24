import Foundation
import Combine
import AppKit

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

    // MARK: - Dependencies

    private let usageService: UsageService
    private let keychainStore: KeychainStore
    private var pollingTimer: Timer?
    private var wakeObserver: NSObjectProtocol?

    // MARK: - Init

    init(usageService: UsageService = UsageService(),
         keychainStore: KeychainStore = KeychainStore()) {
        self.usageService = usageService
        self.keychainStore = keychainStore
        self.pollingInterval = PreferencesStore.shared.pollingInterval
        self.launchAtLoginEnabled = LaunchAtLoginManager.shared.isEnabled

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
        } catch let error as UsageServiceError {
            handleRefreshError(error)
        } catch {
            isStale = (lastSnapshot != nil)
            statusMessage = "Refresh failed: \(error.localizedDescription)"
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

    private func handleRefreshError(_ error: UsageServiceError) {
        switch error {
        case .rateLimited(let cooldownUntil):
            // HTTP 429 circuit breaker — stop polling until cooldown elapses.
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
        case .decoding(let underlying):
            isStale = (lastSnapshot != nil)
            statusMessage = "Unexpected response shape: \(underlying.localizedDescription)"
        }
    }

    // MARK: - Timer management

    private func startPollingTimer() {
        stopPollingTimer()
        let interval = pollingInterval.seconds
        pollingTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in await self.refresh() }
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
}
