# Claude Usage Bar — macOS App Source

Source root: `/Users/muslim/Code/scratches/claudewatch/app/`

This is the exact path Kus should update the persona (`hendra-hend-macos-engineer.md`,
currently says `/apps/macos-app/`) and Plan 001 references to point at.

---

## Chosen layout, and why

**Swift Package Manager (SwiftPM) executable target**, laid out as:

```
app/
├── Package.swift                  # SwiftPM manifest — macOS 13+, executable target
├── .gitignore
├── README.md                      # this file
└── Sources/ClaudeUsageBar/
    ├── App/
    │   ├── ClaudeUsageBarApp.swift # @main entry point — MenuBarExtra + Settings scenes
    │   └── AppModel.swift          # central coordinator: auth, polling, cache, refresh
    ├── Models/
    │   ├── UsageSnapshot.swift     # Codable response DTO + app-facing models
    │   ├── AuthState.swift         # AuthState enum + OAuthToken
    │   └── PollingInterval.swift   # 1/5/15/30 min enum (floor enforced by construction)
    ├── Services/
    │   ├── UsageService.swift      # GET /api/oauth/usage + 429 circuit breaker
    │   ├── KeychainStore.swift     # SecItemAdd/CopyMatching/Update/Delete wrapper
    │   ├── AuthService.swift       # OAuth login flow — STUB, see below
    │   ├── PreferencesStore.swift  # UserDefaults wrapper (non-secret prefs only)
    │   └── LaunchAtLoginManager.swift # SMAppService wrapper
    ├── Views/
    │   ├── MenuBarLabelView.swift  # menu bar icon + session %
    │   ├── DropdownView.swift      # 4 sections + footer
    │   ├── UsageRowView.swift      # reusable label+bar+%+reset row
    │   └── PreferencesView.swift   # interval picker + launch-at-login toggle
    └── Resources/
        └── Info.plist              # LSUIElement=true + bundle identity (see note below)
```

**Why SwiftPM over a raw `.xcodeproj`:** a hand-authored `.xcodeproj` is a large, easy-to-corrupt
binary-ish plist that's painful to write correctly without Xcode itself generating it, and it
doesn't diff cleanly. A `Package.swift` executable target is plain text, fully described in
this repo, and Xcode 15+ opens `Package.swift` directly ("Open" → select the file) and treats
it as a first-class project — you get the full editor, build, run, and debug experience without
me having to hand-roll project.pbxproj internals I can't validate here anyway (no Xcode in this
environment). This matches the recommendation in the task brief (`app/` at repo root, separate
from `.claude/`).

**Trade-off to know about:** a SwiftPM executable target run via `swift run` produces a bare
Unix executable, not a signed `.app` bundle — so `MenuBarExtra`'s `LSUIElement` behavior,
`SMAppService` login-item registration, and Keychain access-group behavior only work correctly
once Xcode packages this as a real `.app` bundle. This is normal and expected; see "What Muslim
needs to do in Xcode" below for the one-time step.

---

## How to open and build (Muslim, in Xcode)

1. Open Xcode (15.0+ recommended; targets macOS 13 Ventura+ at runtime).
2. `File → Open…` → select `app/Package.swift` directly (not the `app/` folder).
3. Xcode resolves the package and shows the `ClaudeUsageBar` scheme. Select
   **My Mac** as the run destination and hit Run (⌘R).
4. **First-run packaging note:** running a SwiftPM executable target with a `MenuBarExtra`
   scene from Xcode generally works fine for local development (Xcode wraps it enough to run
   `LSUIElement`-style apps). If Xcode complains about needing an app bundle / Info.plist for
   any specific API (this is most likely for `SMAppService.mainApp.register()`, which requires
   a *bundled and code-signed* app), the fallback is: `File → New → Target… → macOS → App`,
   name it `ClaudeUsageBar`, then either (a) point its "Copy Bundle Resources" / build phases at
   this package as a local Swift package dependency, or (b) copy the `Sources/ClaudeUsageBar/**`
   files into the new target's group and copy the contents of
   `Sources/ClaudeUsageBar/Resources/Info.plist` into the new target's Info.plist (merge, don't
   replace, if Xcode auto-generated one — the important keys are `LSUIElement=true` and the
   bundle identifier). This is a ~5 minute one-time step; I could not do it myself because it
   requires Xcode's project generation, which isn't available in this environment.
5. Verify command-line build also works (sanity check, not a substitute for the Xcode run):
   ```
   cd app && swift build
   ```
   This was run in this environment and **completed cleanly with zero errors and zero
   warnings** (confirmed by me, this increment) — so the Swift source itself is syntactically
   and type-correct. It does not prove the `MenuBarExtra`/`SMAppService`/Keychain runtime
   behavior, which needs an actual bundled run on your Mac.

---

## What's real vs. what's stubbed

### Real / compile-verified, should work as designed
- **`MenuBarExtra` scene + label** (`ClaudeUsageBarApp.swift`, `MenuBarLabelView.swift`) —
  real SwiftUI, shows icon + session `used_percentage`, `–` when signed out, `*` suffix when
  stale.
- **Dropdown UI** (`DropdownView.swift`, `UsageRowView.swift`) — all four sections (session,
  weekly-all + per-model, Fable, credits), each with label/bar/%/reset-countdown, plus the
  full footer (last-updated, manual refresh, Open Usage Settings, Preferences, Sign Out, Quit).
  Handles signed-out and expired-auth states distinctly (FR-5.2).
- **`UsageService`** (`UsageService.swift`) — real `URLSession` call to
  `GET https://api.anthropic.com/api/oauth/usage` with the `Authorization: Bearer` +
  `anthropic-beta: oauth-2025-04-20` headers from Phase 0. Implements the full polling-safety
  contract: 401/403 → `.unauthorized`, 429 → trips `CircuitBreaker` for 30 min (not just normal
  backoff — Phase 0 confirmed backoff alone doesn't recover from this endpoint's 429s), and a
  pre-flight check that refuses to even make the network call while the breaker is open.
- **`CircuitBreaker`** — small, real, testable state machine (`openUntil` + `trip`/`reset`).
- **`KeychainStore`** (`KeychainStore.swift`) — real `SecItemAdd`/`SecItemCopyMatching`/
  `SecItemUpdate`/`SecItemDelete` calls, own service name
  `tech.hyperjump.ClaudeUsageBar.oauth` (verified distinct from Claude Code's
  `Claude Code-credentials` entry per the Phase 0 decision), `kSecAttrAccessibleAfterFirstUnlock`,
  JSON-encodes `OAuthToken` as the stored blob (never plaintext fields).
- **`PollingInterval`** — the 60s floor is enforced structurally: the enum only has
  1/5/15/30-minute cases, there is no code path that can construct a sub-60s interval.
- **`AppModel`** — real polling `Timer`, real `NSWorkspace.didWakeNotification` observer for
  wake-from-sleep refresh (FR-3.2), real in-memory `lastSnapshot` cache that is preserved
  (never cleared) on a failed refresh — only `isStale` flips — so the UI never goes blank
  (FR-3.4 / graceful degradation).
- **`LaunchAtLoginManager`** — real `SMAppService.mainApp.register()`/`.unregister()` calls.
  Logic is correct; only exercisable once running as a real signed `.app` bundle (see trade-off
  note above) — cannot be verified from this environment.
- **`PreferencesView`** — real interval `Picker` + launch-at-login `Toggle`, bound to
  `AppModel`.

### Stubbed — clearly marked, requires Muslim's live account
- **`AuthService.beginLogin` / `.refreshToken`** (`AuthService.swift`) — structurally wired
  (the `Result<OAuthToken, Error>` completion shape, called correctly from
  `AppModel.signIn()`) but the actual browser handoff + PKCE code exchange is a `TODO`. This
  needs a **registered OAuth client** for this app — Phase 0's research only confirmed the
  token *shape* already sitting in Claude Code's Keychain entry; it did not investigate how to
  register a *new* consumer OAuth client for a third-party app like this one. That's a real
  open question for the next increment, not something I could resolve without Anthropic
  developer access.
- **Response shape fields marked `// ASSUMED SHAPE — verify against live response`** in
  `UsageSnapshot.swift` / `UsageResponseDTO`: `seven_day_by_model` (per-model weekly
  breakdown), `fable`, and `credits`. Phase 0 (`data-source-spike.md`) confirmed `five_hour` /
  `seven_day` with `used_percentage` + `resets_at` field names directly, but did not capture a
  full live JSON payload — so the Fable and credits sections are my best-effort guess at a
  plausible shape, not confirmed fact. The UI already handles their absence gracefully (shows
  "Not present in response" instead of crashing) so a live payload without these fields will
  not break the app — it'll just show the "unavailable" placeholder until you correct the
  `CodingKeys`/DTO to match reality.

---

## Things ONLY Muslim can verify (I cannot do these here — no Xcode, no browser, no live account)

1. **Build in Xcode** — confirm the package opens and actually builds/runs as a real `.app`
   (command-line `swift build` succeeded here, but that's necessary, not sufficient).
2. **OAuth sign-in** — the login flow is stubbed; someone needs to register an OAuth client
   and fill in `AuthService.beginLogin`, then test an actual browser round-trip with your
   claude.ai account.
3. **Live JSON shape** — capture one real `GET /api/oauth/usage` response (e.g. via the
   browser dev tools / an authenticated curl once you have a token) and correct
   `UsageResponseDTO`'s `CodingKeys` for `seven_day_by_model`, `fable`, `credits` if they
   don't match my assumed shape.
4. **Footprint measurement** — idle RSS <30MB, idle CPU <0.1% avg, via Activity Monitor or
   `sample`, over ≥5 min idle, per Plan 001 DoD item and PRD §5/§7. Cannot be measured without
   a running, bundled app.
5. **`SMAppService` launch-at-login toggle** — confirm it actually appears/toggles in
   System Settings → General → Login Items (needs a signed bundle).
6. **Keychain entitlements** — confirm the app's Keychain access group behaves as expected
   once code-signed (unsigned command-line builds use a different, less restrictive Keychain
   ACL context than a properly signed `.app`).
7. **Wake-from-sleep + dropdown-open refresh** — logic is wired (`NSWorkspace` observer +
   `.task` on dropdown appear) but only observable in a running app.

---

## Explicit non-scope (Phase 2/3 — not in this increment, by design)

No notifications, no color-coding/icon-only mode, no history/burn-rate, no multi-account, no
staleness UI beyond the single "stale" marker + banner. If you see any of these, it's a bug —
flag it to Kus/Wawan as scope creep.
