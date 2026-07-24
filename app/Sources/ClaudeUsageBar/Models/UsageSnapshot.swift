import Foundation

/// Decoded + app-friendly representation of `GET /api/oauth/usage`.
///
/// Confirmed against a REAL captured payload (`.claude/diagnosis/live-usage-payload.md`,
/// captured 2026-07-16 by Muslim via live `curl`). This closes the two big Phase-0 unknowns
/// about the response body: the field names for `five_hour`/`seven_day` are `utilization`
/// (not `used_percentage`), and there is no top-level `fable`/`credits`/`seven_day_by_model` —
/// Fable and per-model data live in `limits[]`, credits live in `spend{}`. See that file for
/// the full field-by-field mapping and decode gotchas.
struct UsageSnapshot: Equatable {
    let session: UsageWindow           // "five_hour" window — FR-1.1, FR-2.1
    let weekly: UsageWindow             // "seven_day" window, all-models — FR-2.1
    let weeklyByModel: [ModelUsage]     // Derived from `limits[]` weekly_scoped entries with a model scope.
    let fable: UsageWindow?             // Derived from `limits[]`: weekly_scoped entry whose scope.model.display_name == "Fable".
    let credits: CreditsUsage?          // Derived from `spend{}` (preferred) — see CreditsUsage.
    let fetchedAt: Date
}

/// A single usage window (session or weekly): percentage used + when it resets.
/// `resetsAt` is optional because some `limits[]`-derived windows (e.g. Fable) can have a
/// null `resets_at` in the live payload (confirmed: the Fable entry has `resets_at: null`).
struct UsageWindow: Equatable {
    let usedPercentage: Double   // 0...100
    let resetsAt: Date?
}

/// Per-model breakdown within the weekly window (e.g. Sonnet, Opus, Fable).
/// Confirmed source: `limits[]` entries with `kind == "weekly_scoped"` and a non-nil
/// `scope.model.display_name`. `resets_at` can be null (confirmed on the Fable entry).
struct ModelUsage: Equatable, Identifiable {
    var id: String { modelName }
    let modelName: String
    let usedPercentage: Double
    let resetsAt: Date?
}

/// Credits balance/cap — dollars + % of cap (FR-2.3).
/// Confirmed source: `spend{}` (money-typed; preferred over the parallel `extra_usage{}`
/// fallback view). The live payload has **no reset date on credits at all** — credits
/// convey `disabledReason`/`isEnabled` instead — so `resetsAt` has been dropped entirely
/// (rather than merely made optional) to match the confirmed shape.
struct CreditsUsage: Equatable {
    let usedDollars: Double
    let capDollars: Double
    let isEnabled: Bool
    let disabledReason: String?

    var usedPercentage: Double {
        guard capDollars > 0 else { return 0 }
        return min(100, (usedDollars / capDollars) * 100)
    }
}

// MARK: - Codable wire format

/// Raw decode target for `GET /api/oauth/usage`. Shape confirmed against a real captured
/// payload — see `.claude/diagnosis/live-usage-payload.md`. Only `five_hour`/`seven_day` are
/// guaranteed present; every other top-level key observed live (`seven_day_oauth_apps`,
/// `seven_day_opus`, `seven_day_sonnet`, `seven_day_cowork`, `seven_day_omelette`, `tangelo`,
/// `iguana_necktie`, `omelette_promotional`, `nimbus_quill`, `cinder_cove`, `amber_ladder`)
/// was null on the captured Pro-plan account and is intentionally NOT modeled — they read as
/// feature-flag/experiment placeholders with no stable meaning. `seven_day_by_model`,
/// top-level `fable`, and top-level `credits` do NOT exist in the real response and have been
/// removed; Fable + per-model + credits are all derived from `limits[]` / `spend{}` below.
struct UsageResponseDTO: Decodable {
    let fiveHour: WindowDTO
    let sevenDay: WindowDTO
    let limits: [LimitDTO]?
    let spend: SpendDTO?
    let extraUsage: ExtraUsageDTO?   // Tolerated-optional fallback view; `spend` is source of truth.

    enum CodingKeys: String, CodingKey {
        case fiveHour = "five_hour"
        case sevenDay = "seven_day"
        case limits
        case spend
        case extraUsage = "extra_usage"
    }

    /// `five_hour` / `seven_day` window shape. Percentage field is `utilization` (confirmed
    /// live — NOT `used_percentage`, which was the primary decode-breaker before this fix).
    /// `resets_at` is ISO-8601 with fractional seconds; decoded via the custom strategy set
    /// on `UsageService`'s `JSONDecoder` (plain `.iso8601` throws on the fractional-seconds
    /// format actually returned).
    struct WindowDTO: Decodable {
        let utilization: Double
        let resetsAt: Date?

        enum CodingKeys: String, CodingKey {
            case utilization
            case resetsAt = "resets_at"
        }
    }

    /// One entry of the `limits[]` array — carries session/weekly/Fable/per-model data.
    /// `percent` decodes as Double defensively (confirmed as Int in the live payload, but
    /// `five_hour`/`seven_day`'s sibling field `utilization` is a Double — decode both as
    /// Double so either representation is tolerated).
    struct LimitDTO: Decodable {
        let kind: String?
        let group: String?
        let percent: Double?
        let severity: String?
        let resetsAt: Date?
        let scope: ScopeDTO?
        let isActive: Bool?

        enum CodingKeys: String, CodingKey {
            case kind, group, percent, severity, scope
            case resetsAt = "resets_at"
            case isActive = "is_active"
        }
    }

    struct ScopeDTO: Decodable {
        let model: ModelScopeDTO?
        let surface: String?
    }

    struct ModelScopeDTO: Decodable {
        let id: String?
        let displayName: String?

        enum CodingKeys: String, CodingKey {
            case id
            case displayName = "display_name"
        }
    }

    /// Money-typed spend/credits block — confirmed live source of truth for `CreditsUsage`.
    struct SpendDTO: Decodable {
        let used: MoneyDTO?
        let limit: MoneyDTO?
        let percent: Double?
        let enabled: Bool?
        let disabledReason: String?

        enum CodingKeys: String, CodingKey {
            case used, limit, percent, enabled
            case disabledReason = "disabled_reason"
        }
    }

    /// `amount_minor` + `exponent` → dollars, e.g. `amount_minor: 1001, exponent: 2` → $10.01.
    struct MoneyDTO: Decodable {
        let amountMinor: Int
        let exponent: Int

        enum CodingKeys: String, CodingKey {
            case amountMinor = "amount_minor"
            case exponent
        }

        var dollars: Double {
            Double(amountMinor) / pow(10, Double(exponent))
        }
    }

    /// Parallel fallback view of credits (confirmed live: `used_credits`, `monthly_limit`,
    /// `utilization`, `is_enabled`, `disabled_reason`). Kept tolerated-optional; not the
    /// preferred source (`spend` is money-typed and cleaner).
    struct ExtraUsageDTO: Decodable {
        let isEnabled: Bool?
        let monthlyLimit: Double?
        let usedCredits: Double?
        let disabledReason: String?

        enum CodingKeys: String, CodingKey {
            case isEnabled = "is_enabled"
            case monthlyLimit = "monthly_limit"
            case usedCredits = "used_credits"
            case disabledReason = "disabled_reason"
        }
    }

    /// Maps the wire DTO into the app's internal model, stamping `fetchedAt` at decode time.
    /// Every derived field degrades gracefully if absent (Phase 0 Option-A mandate): a missing
    /// `spend` or empty/missing `limits` never blanks the whole snapshot — only `fable` and
    /// `credits` end up `nil`, `weeklyByModel` ends up `[]`.
    func toSnapshot(fetchedAt: Date = Date()) -> UsageSnapshot {
        let weeklyScopedWithModel = (limits ?? []).filter {
            $0.kind == "weekly_scoped" && $0.scope?.model?.displayName != nil
        }

        let fableEntry = weeklyScopedWithModel.first { $0.scope?.model?.displayName == "Fable" }
        let modelEntries = weeklyScopedWithModel.filter { $0.scope?.model?.displayName != "Fable" }

        let credits: CreditsUsage? = {
            if let spend, let used = spend.used, let limit = spend.limit {
                return CreditsUsage(
                    usedDollars: used.dollars,
                    capDollars: limit.dollars,
                    isEnabled: spend.enabled ?? false,
                    disabledReason: spend.disabledReason
                )
            }
            if let extraUsage, let usedCredits = extraUsage.usedCredits, let monthlyLimit = extraUsage.monthlyLimit {
                // extra_usage's amounts are already in whole currency units (confirmed live:
                // used_credits: 1001.0 / monthly_limit: 4000 corresponds to $10.01 / $40.00
                // once divided by 100 — decimal_places: 2 in the live payload).
                return CreditsUsage(
                    usedDollars: usedCredits / 100,
                    capDollars: monthlyLimit / 100,
                    isEnabled: extraUsage.isEnabled ?? false,
                    disabledReason: extraUsage.disabledReason
                )
            }
            return nil
        }()

        return UsageSnapshot(
            session: UsageWindow(usedPercentage: fiveHour.utilization, resetsAt: fiveHour.resetsAt),
            weekly: UsageWindow(usedPercentage: sevenDay.utilization, resetsAt: sevenDay.resetsAt),
            weeklyByModel: modelEntries.compactMap { entry in
                guard let name = entry.scope?.model?.displayName, let percent = entry.percent else { return nil }
                return ModelUsage(modelName: name, usedPercentage: percent, resetsAt: entry.resetsAt)
            }.sorted { $0.modelName < $1.modelName },
            fable: fableEntry.map { UsageWindow(usedPercentage: $0.percent ?? 0, resetsAt: $0.resetsAt) },
            credits: credits,
            fetchedAt: fetchedAt
        )
    }
}
