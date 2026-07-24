import Foundation
import Network
import AppKit
import CryptoKit

/// Drives the app's own one-time OAuth login flow (Phase 0 decision: the app runs its own
/// login and stores its own token — it does NOT piggyback on Claude Code's Keychain entry).
///
/// **OAuth client:** reuses Claude Code's own public OAuth 2.1 client (Authorization Code +
/// PKCE, no client secret). This is a well-known, hardcoded, non-secret `client_id` — not a
/// registered credential of this app. See `.claude/context/decisions.md`,
/// "2026-07-16 — OAuth Client 'Registration' Blocker RESOLVED", which is the source of truth
/// for every constant below.
final class AuthService {
    static let shared = AuthService()

    // MARK: - OAuth constants (verbatim from decisions.md)

    /// Claude Code's public OAuth client id. Non-secret by design (public client, PKCE-only).
    static let clientID = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"

    static let authorizeURL = URL(string: "https://claude.ai/oauth/authorize")!

    /// Token endpoint. `platform.claude.com` is the newer-documented hostname; older writeups
    /// show `console.anthropic.com/v1/oauth/token` for the same service.
    /// ASSUMPTION — verify live: confirm `platform.claude.com/v1/oauth/token` is currently
    /// live for both the authorization_code and refresh_token grants; fall back to
    /// `console.anthropic.com/v1/oauth/token` if it 404s/DNS-fails during Muslim's round-trip.
    static let tokenURL = URL(string: "https://platform.claude.com/v1/oauth/token")!

    /// Space-separated scopes. `user:profile` grants usage read (required); `user:inference`
    /// matches what Claude Code itself requests.
    static let scopes = "user:profile user:inference"

    /// Login flow timeout — tear down the loopback listener and fail gracefully rather than
    /// hang forever if the user never completes the browser consent step.
    static let loginTimeout: TimeInterval = 180 // 3 minutes

    enum AuthServiceError: Error, LocalizedError {
        case listenerFailed(Error)
        case timedOut
        case userCancelled
        case stateMismatch
        case invalidCallback
        case tokenExchangeFailed(String)
        case refreshFailed(String)
        case invalidResponse

        var errorDescription: String? {
            switch self {
            case .listenerFailed(let error):
                return "Could not start local sign-in listener: \(error.localizedDescription)"
            case .timedOut:
                return "Sign-in timed out — please try again."
            case .userCancelled:
                return "Sign-in was cancelled."
            case .stateMismatch:
                return "Sign-in response failed validation (state mismatch) — please try again."
            case .invalidCallback:
                return "Sign-in callback was malformed — please try again."
            case .tokenExchangeFailed(let detail):
                return "Could not complete sign-in: \(detail)"
            case .refreshFailed(let detail):
                return "Could not refresh session: \(detail)"
            case .invalidResponse:
                return "Unexpected response from Anthropic's sign-in service."
            }
        }
    }

    /// Strong reference to the in-flight login attempt. Without this, `LoginSession` (which
    /// nothing else retains) would be deallocated the moment `beginLogin` returns, tearing
    /// down its `NWListener` before the browser could ever call back. Cleared once the
    /// session finishes (success, failure, or timeout).
    private var activeLoginSession: LoginSession?

    private init() {}

    // MARK: - Login

    /// Begins the OAuth login flow:
    ///   1. Generate PKCE verifier/challenge + random `state`.
    ///   2. Start a transient loopback HTTP listener on an OS-assigned free port.
    ///   3. Open the system browser to the authorize URL with `redirect_uri` pointing at that
    ///      listener.
    ///   4. On the single incoming `/callback` request, parse `code`/`state`, validate `state`,
    ///      tear down the listener, and exchange the code for tokens.
    ///   5. Call `completion` with the resulting `OAuthToken`, or a descriptive failure.
    ///
    /// Not `@MainActor` — `completion` may fire on an arbitrary queue (the listener's queue or
    /// a URLSession delegate queue). Callers (AppModel) are responsible for hopping back to
    /// the main actor.
    func beginLogin(completion: @escaping (Result<OAuthToken, Error>) -> Void) {
        let verifier = Self.makeCodeVerifier()
        let challenge = Self.codeChallenge(for: verifier)
        let state = Self.makeState()

        let session = LoginSession(
            codeVerifier: verifier,
            state: state,
            completion: { [weak self] result in
                self?.activeLoginSession = nil
                completion(result)
            }
        )
        // Retain the session for the duration of the login attempt (see property doc comment).
        activeLoginSession = session

        do {
            try session.start()
        } catch {
            activeLoginSession = nil
            completion(.failure(AuthServiceError.listenerFailed(error)))
            return
        }

        let authorizeURL = Self.buildAuthorizeURL(
            redirectURI: session.redirectURI,
            codeChallenge: challenge,
            state: state
        )
        NSWorkspace.shared.open(authorizeURL)
    }

    // MARK: - Refresh

    /// Exchanges a refresh token for a new access token. Refresh-token rotation is enabled on
    /// the token endpoint, so the rotated `refresh_token` returned in the response is persisted
    /// into the new `OAuthToken` — never reuse the old refresh token after a successful refresh.
    ///
    /// Not `@MainActor` — completion may fire off the main thread; callers hop as needed.
    func refreshToken(_ token: OAuthToken, completion: @escaping (Result<OAuthToken, Error>) -> Void) {
        var request = URLRequest(url: Self.tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let body: [String: String] = [
            "grant_type": "refresh_token",
            "refresh_token": token.refreshToken,
            "client_id": Self.clientID
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)

        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error {
                completion(.failure(AuthServiceError.refreshFailed(error.localizedDescription)))
                return
            }
            guard let http = response as? HTTPURLResponse else {
                completion(.failure(AuthServiceError.invalidResponse))
                return
            }
            guard (200..<300).contains(http.statusCode), let data else {
                let detail = data.flatMap { String(data: $0, encoding: .utf8) } ?? "HTTP \(http.statusCode)"
                completion(.failure(AuthServiceError.refreshFailed(detail)))
                return
            }

            do {
                let tokenResponse = try JSONDecoder().decode(TokenResponse.self, from: data)
                let newToken = OAuthToken(
                    accessToken: tokenResponse.accessToken,
                    refreshToken: tokenResponse.refreshToken,
                    expiresAt: Date().addingTimeInterval(tokenResponse.expiresIn)
                )
                completion(.success(newToken))
            } catch {
                completion(.failure(AuthServiceError.refreshFailed("decode error: \(error.localizedDescription)")))
            }
        }.resume()
    }

    // MARK: - Authorize URL construction

    private static func buildAuthorizeURL(redirectURI: String, codeChallenge: String, state: String) -> URL {
        var components = URLComponents(url: authorizeURL, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "scope", value: scopes),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state)
        ]
        return components.url!
    }

    // MARK: - PKCE helpers

    /// Cryptographically-random, unreserved-URL-safe verifier, 43–128 chars (RFC 7636 §4.1).
    /// 64 random bytes -> 86 base64url chars, comfortably within range.
    private static func makeCodeVerifier() -> String {
        base64URLEncode(randomBytes(count: 64))
    }

    private static func codeChallenge(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return base64URLEncode(Data(digest))
    }

    private static func makeState() -> String {
        base64URLEncode(randomBytes(count: 32))
    }

    private static func randomBytes(count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed")
        return Data(bytes)
    }

    private static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

// MARK: - Token endpoint response shape

/// ASSUMPTION — verify live: field names (`access_token`/`refresh_token`/`expires_in`) match
/// the community-documented shape (openusage, akashmohan writeup); Anthropic's token endpoint
/// is undocumented for third parties, so this has not been round-trip-verified against a live
/// response.
private struct TokenResponse: Decodable {
    let accessToken: String
    let refreshToken: String
    let expiresIn: TimeInterval

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
    }
}

// MARK: - Loopback login session

/// Owns one login attempt end-to-end: a transient `NWListener` bound to 127.0.0.1 on an
/// OS-assigned free port, a timeout, and the code->token exchange. Single-use: the listener
/// is torn down after the first callback request (success or malformed) or on timeout.
private final class LoginSession {
    private let codeVerifier: String
    private let state: String
    private let completion: (Result<OAuthToken, Error>) -> Void

    private var listener: NWListener?
    private var connection: NWConnection?
    private var timeoutWorkItem: DispatchWorkItem?
    private let queue = DispatchQueue(label: "tech.hyperjump.ClaudeUsageBar.oauth.loopback")
    private var finished = false

    private(set) var redirectURI = ""

    init(codeVerifier: String, state: String, completion: @escaping (Result<OAuthToken, Error>) -> Void) {
        self.codeVerifier = codeVerifier
        self.state = state
        self.completion = completion
    }

    /// Starts the loopback listener synchronously (binds + reads back the assigned port)
    /// so `redirectURI` is populated before this method returns.
    func start() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)

        let listener = try NWListener(using: parameters)
        self.listener = listener

        let portSemaphore = DispatchSemaphore(value: 0)
        var boundPort: UInt16?

        listener.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                boundPort = listener.port?.rawValue
                portSemaphore.signal()
            case .failed(let error):
                portSemaphore.signal()
                self?.finish(.failure(AuthService.AuthServiceError.listenerFailed(error)))
            default:
                break
            }
        }

        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }

        listener.start(queue: queue)

        // Block briefly for the OS to assign the port; this mirrors the synchronous contract
        // `beginLogin` needs (it must build the authorize URL with the real redirect URI
        // before returning control to the caller / opening the browser).
        _ = portSemaphore.wait(timeout: .now() + 5)

        guard let port = boundPort else {
            listener.cancel()
            throw AuthService.AuthServiceError.listenerFailed(URLError(.cannotConnectToHost))
        }

        redirectURI = "http://localhost:\(port)/callback"
        armTimeout()
    }

    private func armTimeout() {
        let work = DispatchWorkItem { [weak self] in
            self?.finish(.failure(AuthService.AuthServiceError.timedOut))
        }
        timeoutWorkItem = work
        queue.asyncAfter(deadline: .now() + AuthService.loginTimeout, execute: work)
    }

    private func accept(_ connection: NWConnection) {
        self.connection = connection
        connection.stateUpdateHandler = { [weak self] state in
            if case .ready = state {
                self?.receiveRequest(on: connection)
            }
        }
        connection.start(queue: queue)
    }

    /// Accumulated bytes of the incoming callback request across possibly-fragmented reads.
    private var requestBuffer = Data()
    private static let maxRequestBytes = 64 * 1024

    private func receiveRequest(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: Self.maxRequestBytes) { [weak self] data, _, isComplete, error in
            guard let self else { return }

            if let data, !data.isEmpty {
                self.requestBuffer.append(data)
            }

            // We only need the request line (first line), which lives in the request head —
            // so stop as soon as we've seen the end-of-headers marker. Keep reading if the
            // browser split the GET across TCP segments. Guard against unbounded growth.
            let headersComplete = self.requestBuffer.range(of: Data("\r\n\r\n".utf8)) != nil
            if headersComplete || isComplete || error != nil || self.requestBuffer.count >= Self.maxRequestBytes {
                guard let text = String(data: self.requestBuffer, encoding: .utf8), !text.isEmpty else {
                    self.respond(on: connection, ok: false)
                    self.finish(.failure(AuthService.AuthServiceError.invalidCallback))
                    return
                }
                self.handleRequestLine(text, connection: connection)
            } else {
                // Partial request — keep reading on the same serial queue until headers complete.
                self.receiveRequest(on: connection)
            }
        }
    }

    /// Parses the raw HTTP request line, e.g. `GET /callback?code=...&state=...#state HTTP/1.1`.
    /// Defensively handles both the standard `?code=&state=` query form AND a fragment-joined
    /// `code#state` combined value per the decision log's callback note.
    private func handleRequestLine(_ requestText: String, connection: NWConnection) {
        guard let firstLine = requestText.split(separator: "\r\n").first,
              let pathPart = firstLine.split(separator: " ", maxSplits: 2).dropFirst().first else {
            respond(on: connection, ok: false)
            finish(.failure(AuthService.AuthServiceError.invalidCallback))
            return
        }

        let rawPath = String(pathPart)
        var code: String?
        var returnedState: String?

        if let components = URLComponents(string: rawPath) {
            code = components.queryItems?.first(where: { $0.name == "code" })?.value
            returnedState = components.queryItems?.first(where: { $0.name == "state" })?.value

            // Fragment-joined `code#state` form: some callbacks append `#state` to the code
            // value itself rather than a separate query param.
            if returnedState == nil, let combined = code, combined.contains("#") {
                let parts = combined.split(separator: "#", maxSplits: 1).map(String.init)
                code = parts.first
                returnedState = parts.count > 1 ? parts[1] : nil
            }
        }

        guard let authCode = code else {
            respond(on: connection, ok: false)
            finish(.failure(AuthService.AuthServiceError.invalidCallback))
            return
        }

        respond(on: connection, ok: true)

        guard returnedState == state else {
            finish(.failure(AuthService.AuthServiceError.stateMismatch))
            return
        }

        exchangeCode(authCode, redirectURI: redirectURI)
    }

    private func respond(on connection: NWConnection, ok: Bool) {
        let title = ok ? "Signed in" : "Sign-in failed"
        let message = ok
            ? "You can close this window and return to Claude Usage Bar."
            : "Something went wrong. You can close this window and try again in Claude Usage Bar."
        let html = """
        <!DOCTYPE html><html><head><title>\(title)</title></head>\
        <body style="font-family:-apple-system,sans-serif;text-align:center;padding-top:4rem;">\
        <h2>\(title)</h2><p>\(message)</p></body></html>
        """
        let bodyData = Data(html.utf8)
        let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(bodyData.count)\r\nConnection: close\r\n\r\n"
        var responseData = Data(response.utf8)
        responseData.append(bodyData)

        connection.send(content: responseData, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private func exchangeCode(_ code: String, redirectURI: String) {
        var request = URLRequest(url: AuthService.tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let body: [String: String] = [
            "grant_type": "authorization_code",
            "code": code,
            "state": state,
            "client_id": AuthService.clientID,
            "redirect_uri": redirectURI,
            "code_verifier": codeVerifier
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)

        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            guard let self else { return }
            if let error {
                self.finish(.failure(AuthService.AuthServiceError.tokenExchangeFailed(error.localizedDescription)))
                return
            }
            guard let http = response as? HTTPURLResponse else {
                self.finish(.failure(AuthService.AuthServiceError.invalidResponse))
                return
            }
            guard (200..<300).contains(http.statusCode), let data else {
                let detail = data.flatMap { String(data: $0, encoding: .utf8) } ?? "HTTP \(http.statusCode)"
                self.finish(.failure(AuthService.AuthServiceError.tokenExchangeFailed(detail)))
                return
            }

            do {
                let tokenResponse = try JSONDecoder().decode(TokenResponse.self, from: data)
                let token = OAuthToken(
                    accessToken: tokenResponse.accessToken,
                    refreshToken: tokenResponse.refreshToken,
                    expiresAt: Date().addingTimeInterval(tokenResponse.expiresIn)
                )
                self.finish(.success(token))
            } catch {
                self.finish(.failure(AuthService.AuthServiceError.tokenExchangeFailed("decode error: \(error.localizedDescription)")))
            }
        }.resume()
    }

    private func finish(_ result: Result<OAuthToken, Error>) {
        queue.async { [weak self] in
            guard let self, !self.finished else { return }
            self.finished = true
            self.timeoutWorkItem?.cancel()
            self.listener?.cancel()
            self.connection?.cancel()
            self.completion(result)
        }
    }
}
