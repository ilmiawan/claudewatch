import Foundation

/// Auth lifecycle state for the app's own OAuth session (decoupled from Claude Code's
/// own Keychain entry — see Phase 0 decision in `.claude/context/decisions.md`).
enum AuthState: Equatable {
    case signedOut
    case signedIn
    /// Token present but expired/invalid — FR-5.2: must show "Sign in again", never fail silently.
    case expired
}

/// The app's own OAuth token, persisted in its own Keychain entry (service name
/// `KeychainStore.serviceName`) — never in `Claude Code-credentials`, per Phase 0 decision.
struct OAuthToken: Codable, Equatable {
    let accessToken: String
    let refreshToken: String
    let expiresAt: Date

    var isExpired: Bool {
        // Small safety margin so we don't fire a request with a token that expires mid-flight.
        Date() >= expiresAt.addingTimeInterval(-30)
    }
}
