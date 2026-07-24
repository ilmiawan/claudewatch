import Foundation
import UserNotifications

/// Thin wrapper around `UNUserNotificationCenter` — the only place in the app that talks to
/// the notification framework directly, so `AppModel`/`NotificationDedupEngine` stay
/// testable without it. FR-4.1/FR-4.4.
///
/// Permission handling: authorization is requested lazily, on first use (the first time a
/// threshold is actually crossed and would otherwise notify), not at app launch — an idle
/// user who never approaches a threshold is never interrupted by a permission prompt. The
/// result is cached in-memory for the process lifetime; if the user denies, we never
/// re-prompt (respecting macOS convention — re-prompting after a denial is a silent no-op in
/// `UNUserNotificationCenter` anyway, so caching just avoids redundant calls).
@MainActor
final class NotificationService {
    static let shared = NotificationService()

    private let center: UNUserNotificationCenter
    private var authorizationStatus: UNAuthorizationStatus?
    private var didRequestThisLaunch = false

    init(center: UNUserNotificationCenter = .current()) {
        self.center = center
    }

    /// Ensures we've asked for permission at least once, then posts the notification if (and
    /// only if) authorization is granted. Safe to call unconditionally — denied/undetermined
    /// states are handled gracefully (no crash, no repeated prompting beyond the OS's own
    /// first-ask).
    func post(title: String, body: String) async {
        let status = await currentAuthorizationStatus()
        switch status {
        case .authorized, .provisional:
            await deliver(title: title, body: body)
        case .notDetermined:
            let granted = await requestAuthorization()
            if granted {
                await deliver(title: title, body: body)
            }
        case .denied:
            return // User said no — respect it silently, never re-prompt (FR-4.1 constraint).
        @unknown default:
            return
        }
    }

    private func currentAuthorizationStatus() async -> UNAuthorizationStatus {
        if let authorizationStatus, didRequestThisLaunch {
            return authorizationStatus
        }
        let settings = await center.notificationSettings()
        authorizationStatus = settings.authorizationStatus
        return settings.authorizationStatus
    }

    private func requestAuthorization() async -> Bool {
        didRequestThisLaunch = true
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound])
            authorizationStatus = granted ? .authorized : .denied
            return granted
        } catch {
            // Permission request itself failing (rare — e.g. no bundle identity in an
            // unsigned `swift run` binary) must never crash the app; treat as denied.
            authorizationStatus = .denied
            return false
        }
    }

    private func deliver(title: String, body: String) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        do {
            try await center.add(request)
        } catch {
            // Best-effort: a failed local delivery (e.g. no bundle identity when run via
            // `swift run` outside Xcode) must not crash or block polling — see README's
            // existing "bare executable vs signed .app bundle" caveat for SMAppService, same
            // class of limitation applies here.
        }
    }
}
