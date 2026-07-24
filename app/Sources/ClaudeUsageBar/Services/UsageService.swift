import Foundation

/// Errors surfaced by `UsageService.fetchUsage`. `AppModel` maps each case to a
/// user-facing status message and to the correct auth/staleness transition.
enum UsageServiceError: Error {
    case unauthorized                        // 401/403 — token invalid, prompt re-sign-in (FR-5.2)
    case rateLimited(cooldownUntil: Date)     // 429 — trip circuit breaker
    case circuitOpen(until: Date)             // request was blocked locally, breaker still open
    case network(Error)
    case decoding(Error)
}

/// Fetches usage data from the undocumented `GET /api/oauth/usage` endpoint identified in
/// Phase 0 (`.claude/diagnosis/data-source-spike.md`), and enforces the polling-safety
/// contract from that spike:
///   - Default interval 300s / floor 60s is enforced by `PollingInterval` (UI-level), not here.
///   - HTTP 429 circuit breaker: stop calling this endpoint for >=30 min after any 429.
///   - Graceful degradation: callers (AppModel) keep last-known data on any failure.
final class UsageService {
    static let endpoint = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    // NOTE: the OAuth-client decision log ("2026-07-16 — OAuth Client 'Registration' Blocker
    // RESOLVED") shows Claude Code sending the fuller value
    // "oauth-2025-04-20,claude-code-20250219" for *inference* calls. This usage-read endpoint
    // was Phase 0-verified with the shorter value below; left as-is per Phase 0 (not an
    // inference call, so the "You are Claude Code…" system-prompt / full-beta-string
    // requirement may not apply) — verify live if `/api/oauth/usage` ever rejects this token.
    static let oauthBetaHeaderValue = "oauth-2025-04-20"

    private let session: URLSession
    let circuitBreaker: CircuitBreaker

    init(session: URLSession = .shared, circuitBreaker: CircuitBreaker = CircuitBreaker()) {
        self.session = session
        self.circuitBreaker = circuitBreaker
    }

    /// Confirmed live payload (`.claude/diagnosis/live-usage-payload.md`) sends `resets_at`
    /// as ISO-8601 WITH fractional seconds, e.g. `2026-07-16T13:49:59.624747+00:00`.
    /// `JSONDecoder.dateDecodingStrategy = .iso8601` does NOT parse fractional seconds and
    /// throws on this exact payload — that was the second confirmed decode-breaker (the
    /// first being `used_percentage` vs `utilization`). Try fractional-seconds first, then
    /// fall back to the plain ISO-8601 formatter, so both representations are tolerated.
    private static let iso8601WithFractionalSeconds: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let iso8601Plain: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    static func decodeISO8601DateTolerantOfFractionalSeconds(_ decoder: Decoder) throws -> Date {
        let container = try decoder.singleValueContainer()
        let dateString = try container.decode(String.self)
        if let date = iso8601WithFractionalSeconds.date(from: dateString) {
            return date
        }
        if let date = iso8601Plain.date(from: dateString) {
            return date
        }
        throw DecodingError.dataCorruptedError(
            in: container,
            debugDescription: "Expected ISO-8601 date string (with or without fractional seconds), got: \(dateString)"
        )
    }

    /// Performs the authenticated GET and decodes into `UsageSnapshot`.
    /// Throws `.circuitOpen` immediately (no network call) if the 429 cooldown hasn't elapsed.
    func fetchUsage(token: OAuthToken) async throws -> UsageSnapshot {
        if let openUntil = circuitBreaker.openUntil, openUntil > Date() {
            throw UsageServiceError.circuitOpen(until: openUntil)
        }

        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue(Self.oauthBetaHeaderValue, forHTTPHeaderField: "anthropic-beta")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw UsageServiceError.network(error)
        }

        guard let http = response as? HTTPURLResponse else {
            throw UsageServiceError.network(URLError(.badServerResponse))
        }

        switch http.statusCode {
        case 200..<300:
            circuitBreaker.reset()
            do {
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .custom { decoder in
                    try Self.decodeISO8601DateTolerantOfFractionalSeconds(decoder)
                }
                let dto = try decoder.decode(UsageResponseDTO.self, from: data)
                return dto.toSnapshot()
            } catch {
                throw UsageServiceError.decoding(error)
            }

        case 401, 403:
            throw UsageServiceError.unauthorized

        case 429:
            // Confirmed live failure mode (GitHub issue anthropics/claude-code#31637):
            // standard exponential backoff does NOT reliably recover for hours. Trip a
            // hard cool-down instead of retrying on any normal schedule.
            let cooldownUntil = Date().addingTimeInterval(CircuitBreaker.defaultCooldown)
            throw UsageServiceError.rateLimited(cooldownUntil: cooldownUntil)

        default:
            throw UsageServiceError.network(
                NSError(domain: "UsageService", code: http.statusCode,
                        userInfo: [NSLocalizedDescriptionKey: "Unexpected HTTP \(http.statusCode)"])
            )
        }
    }
}

/// Tracks the 429 circuit-breaker cooldown window. Recommended cooldown is >=30 minutes
/// per Phase 0 findings; default here is 30 minutes exactly (the floor of that recommendation).
final class CircuitBreaker {
    static let defaultCooldown: TimeInterval = 30 * 60 // 30 minutes, per Phase 0 §4 recommendation

    private(set) var openUntil: Date?

    func trip(until date: Date) {
        // Never shorten an existing cooldown.
        if let current = openUntil, current > date { return }
        openUntil = date
    }

    func reset() {
        openUntil = nil
    }
}
