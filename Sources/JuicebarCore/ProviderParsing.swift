import Foundation

/// A CLI profile that is probably signed in to the wrong account.
public enum LoginIssue: Equatable, Sendable {
    case unexpected(String)
    case shared([AccountConfiguration])
}

/// CLIs name the login only when their account data is readable. The fallback must never count as an account switch.
public enum AccountIdentity {
    public static func fallback(for configuration: AccountConfiguration) -> String {
        configuration.provider == .claude ? stableID("claude|\(configuration.profileDirectory)|\(configuration.id)") : stableID("\(configuration.provider.rawValue)|\(configuration.id)")
    }

    /// Both the app and one-shot quota reads must keep history only for the same login.
    package static func preparing(_ snapshot: AccountSnapshot, previous: AccountSnapshot?, configuration: AccountConfiguration) -> AccountSnapshot {
        let reconciled = reconcile(snapshot, previous: previous, configuration: configuration)
        var result = QuotaPeriod.normalizing(reconciled.snapshot, previous: previous)
        if result.dailyUsage.isEmpty, let previous, result.identity == previous.identity {
            result.dailyUsage = previous.dailyUsage
        }
        return result
    }

    public static func loginKey(_ email: String?) -> String? {
        guard let email = email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !email.isEmpty else { return nil }
        return stableID("email|\(email)")
    }

    public static func loginIssue(for account: AccountConfiguration, accounts: [AccountConfiguration], snapshots: [String: AccountSnapshot]) -> LoginIssue? {
        guard account.enabled, [.codex, .claude].contains(account.provider) else { return nil }
        if let expected = account.expectedLogin, let actual = snapshots[account.id]?.loginKey {
            // A confirmed login is right, even if another profile shares it by mistake.
            return loginKey(expected) == actual ? nil : .unexpected(expected)
        }
        let others = sharingLogin(with: account, accounts: accounts, snapshots: snapshots)
        return others.isEmpty ? nil : .shared(others)
    }

    /// Other enabled accounts whose CLI profile is signed in to the same login. Fallback identities prove nothing and never match.
    static func sharingLogin(with account: AccountConfiguration, accounts: [AccountConfiguration], snapshots: [String: AccountSnapshot]) -> [AccountConfiguration] {
        guard account.enabled, [.codex, .claude].contains(account.provider),
              let identity = snapshots[account.id]?.identity, identity != fallback(for: account) else { return [] }
        return accounts.filter { $0.id != account.id && $0.enabled && $0.provider == account.provider && snapshots[$0.id]?.identity == identity }
    }

    /// Keeps the known login when only the fallback was readable. History belongs to another login only if both identities are real.
    public static func reconcile(_ snapshot: AccountSnapshot, previous: AccountSnapshot?, configuration: AccountConfiguration) -> (snapshot: AccountSnapshot, switchedLogin: Bool) {
        guard let previous, previous.identity != snapshot.identity else { return (snapshot, false) }
        let fallback = fallback(for: configuration)
        guard snapshot.identity != fallback else {
            var kept = snapshot; kept.identity = previous.identity
            return (kept, false)
        }
        return (snapshot, previous.identity != fallback)
    }
}

public enum ProviderParsing {
    static func addingCost(_ value: Double, to total: Double) throws -> Double {
        let result = total + value
        guard QuotaNumbers.isPercent(value), QuotaNumbers.isPercent(total), result.isFinite else {
            throw ProviderFailure.invalidData(tr("Unbekanntes Budget- oder Kostenformat."))
        }
        return result
    }
    public static func costBucket(_ bucket: [String: Any], provider: ProviderKind) throws -> Double {
        guard let rows = bucket["results"] as? [[String: Any]] else { throw ProviderFailure.invalidData(tr("Kostenbericht enthält keine lesbaren Ergebnisse.")) }
        return try rows.reduce(0) { total, row in
            if provider == .openaiAPI {
                guard let amount = row["amount"] as? [String: Any], (amount["currency"] as? String)?.lowercased() == "usd", let value = JSONValue.amount(amount["value"]) else { throw ProviderFailure.invalidData(tr("Unbekannte Währung oder Kosteneinheit.")) }
                return try addingCost(value, to: total)
            }
            guard provider == .anthropicAPI, (row["currency"] as? String)?.uppercased() == "USD", let cents = JSONValue.amount(row["amount"]), cents >= 0 else { throw ProviderFailure.invalidData(tr("Unbekannte Währung oder Kosteneinheit.")) }
            return try addingCost(cents / 100, to: total)
        }
    }
    public static func codex(_ payload: [String: Any], configuration: AccountConfiguration, account: [String: Any] = [:], now: Date = Date()) throws -> AccountSnapshot {
        let rawAccount = account["account"] as? [String: Any] ?? [:]
        let identityValue = payload["accountId"] as? String ?? rawAccount["email"] as? String
        var windows: [QuotaWindow] = []
        var buckets = payload["rateLimitsByLimitId"] as? [String: [String: Any]] ?? [:]
        // The single-bucket view can carry the personal credit balance even when
        // the multi-bucket view only supplies limits. Never add duplicate buckets.
        if let limits = payload["rateLimits"] as? [String: Any] {
            let id = limits["limitId"] as? String ?? "codex"
            if buckets[id] == nil { buckets[id] = limits }
            else if !(buckets[id]?["credits"] is [String: Any]) { buckets[id]?["credits"] = limits["credits"] }
        }
        var money: [MoneyMetric] = []
        for (bucketID, bucket) in buckets.sorted(by: { $0.key < $1.key }) {
            let name = bucket["limitName"] as? String
            for key in ["primary", "secondary"] {
                guard let raw = bucket[key] as? [String: Any] else { continue }
                guard let used = JSONValue.number(raw["usedPercent"]), used >= 0 else { throw ProviderFailure.invalidData(tr("Codex liefert ein unbekanntes Limitformat.")) }
                let duration = QuotaNumbers.duration(JSONValue.number(raw["windowDurationMins"]).map { $0 * 60 })
                let title = JSONValue.title(duration: duration, fallback: key == "primary" ? "Verbrauch" : tr("Weiteres Limit"))
                windows.append(QuotaWindow(id: "\(bucketID).\(key)", title: name.map { "\($0) · \(title)" } ?? title,
                                           usedPercent: used, resetsAt: JSONValue.date(raw["resetsAt"]), duration: duration, scope: .account))
            }
            if let credit = bucket["credits"] as? [String: Any], let balance = JSONValue.amount(credit["balance"]) {
                // Provider credits are not USD. Their unit must remain visible.
                money.append(MoneyMetric(id: "\(bucketID).credits", title: tr("Guthaben"), amount: balance, currency: "Credits"))
            }
        }
        let inventory = payload["rateLimitResetCredits"] as? [String: Any]
        let benefits = (inventory?["credits"] as? [[String: Any]] ?? []).compactMap { raw -> ResetBenefit? in
            guard let id = raw["id"] as? String, !id.isEmpty else { return nil }
            let status = BenefitStatus(rawValue: raw["status"] as? String ?? "") ?? .unknown
            return ResetBenefit(id: id, title: raw["title"] as? String ?? tr("Angesparter Reset"), scope: "Codex-Limits",
                                expiresAt: JSONValue.date(raw["expiresAt"]), status: status)
        }
        let count = QuotaNumbers.count(JSONValue.number(inventory?["availableCount"]))
        if let rawCount = inventory?["availableCount"], !(rawCount is NSNull), count == nil {
            throw ProviderFailure.invalidData(tr("Codex liefert ein unbekanntes Limitformat."))
        }
        guard !windows.isEmpty || inventory != nil || !money.isEmpty else {
            throw ProviderFailure.unsupported(tr("Für diese Anmeldung sind keine Abo-Limits verfügbar. Für API-Kosten ein API-Konto hinzufügen."))
        }
        var snapshot = AccountSnapshot(configurationID: configuration.id, identity: identityValue.map { stableID("codex|\($0)") } ?? AccountIdentity.fallback(for: configuration),
                               plan: PlanLabels.codex(rawAccount["planType"] as? String ?? (payload["rateLimits"] as? [String: Any])?["planType"] as? String), observedAt: now, source: "Codex App Server",
                               windows: windows, benefits: benefits, benefitCount: count,
                               benefitsChecked: inventory?["credits"] is [[String: Any]], money: money)
        snapshot.loginKey = AccountIdentity.loginKey(rawAccount["email"] as? String)
        return snapshot
    }

    public static func claude(_ payload: [String: Any], configuration: AccountConfiguration, now: Date = Date()) throws -> AccountSnapshot {
        guard payload["rate_limits_available"] as? Bool != false,
              let limits = payload["rate_limits"] as? [String: Any] else {
            throw ProviderFailure.unsupported(tr("Claude meldet keine Abo-Limits. CLI-Anmeldung und Version prüfen."))
        }
        var windows: [QuotaWindow] = []
        for (key, value) in limits.sorted(by: { $0.key < $1.key }) {
            guard ClaudeQuotaFields.windowIDs.contains(key), let raw = value as? [String: Any], raw["resets_at"] != nil,
                  let used = JSONValue.number(raw["utilization"]), used >= 0 else { continue }
            let duration: Double? = key == "five_hour" ? 18000 : key.hasPrefix("seven_day") ? 604800 : nil
            let title: String
            switch key {
            case "five_hour": title = tr("5 Stunden")
            case "seven_day": title = tr("Woche")
            case "seven_day_opus": title = tr("Opus · Woche")
            case "seven_day_sonnet": title = tr("Sonnet · Woche")
            default: title = key.replacingOccurrences(of: "_", with: " ").capitalized
            }
            windows.append(QuotaWindow(id: key, title: title, usedPercent: used,
                                       resetsAt: JSONValue.date(raw["resets_at"]), duration: duration, supportsPace: duration != nil,
                                       scope: key == "seven_day_oauth_apps" ? .app : ["seven_day_opus", "seven_day_sonnet"].contains(key) ? .model : .account))
        }
        for raw in limits["model_scoped"] as? [[String: Any]] ?? [] {
            guard let name = raw["display_name"] as? String, let used = JSONValue.number(raw["utilization"]), used >= 0 else { continue }
            windows.append(QuotaWindow(id: "model.\(name)", title: tr("{0} · Woche", name), usedPercent: used,
                                       resetsAt: JSONValue.date(raw["resets_at"]), duration: 604800, kind: .weekly, scope: .model))
        }
        guard !windows.isEmpty else { throw ProviderFailure.invalidData(tr("Claude hat keine lesbaren Limitwerte geliefert.")) }
        return AccountSnapshot(configurationID: configuration.id,
                               identity: AccountIdentity.fallback(for: configuration),
                               plan: PlanLabels.claude(payload["subscription_type"] as? String, tier: payload["rate_limit_tier"] as? String), observedAt: now,
                               source: "Claude Code · get_usage", windows: windows,
                               notice: tr("Reset-Angebote sind noch nicht verfügbar. Ein Ablaufdatum kann manuell ergänzt werden."))
    }

    public static func openCodeGo(_ payload: [String: Any], configuration: AccountConfiguration, identity: String, now: Date = Date()) throws -> AccountSnapshot {
        guard let usage = payload["usage"] as? [String: Any] else { throw ProviderFailure.invalidData(tr("OpenCode Go liefert ein unbekanntes Antwortformat.")) }
        let windows: [QuotaWindow] = usage.sorted(by: { $0.key < $1.key }).compactMap { key, value in
            guard let raw = value as? [String: Any], let percent = JSONValue.number(raw["percent"]), percent >= 0 else { return nil }
            let title = ["rolling": tr("5 Stunden"), "weekly": tr("Woche"), "monthly": tr("Monat")][key] ?? key.capitalized
            let duration: Double? = key == "weekly" ? 604800 : nil
            return QuotaWindow(id: key, title: title, usedPercent: percent, resetsAt: JSONValue.date(raw["resetsAt"]),
                               duration: duration, supportsPace: key == "weekly",
                               kind: ["rolling": .short, "weekly": .weekly, "monthly": .monthly][key] ?? .unknown,
                               scope: ["rolling", "weekly", "monthly"].contains(key) ? .account : .unknown)
        }
        guard !windows.isEmpty else { throw ProviderFailure.invalidData(tr("OpenCode Go hat keine lesbaren Limitwerte geliefert.")) }
        return AccountSnapshot(configurationID: configuration.id, identity: identity, plan: "Go", observedAt: now,
                               source: "OpenCode Go", windows: windows)
    }
}

/// Only fields with an established quota meaning belong in the UI. Claude also
/// returns internal buckets with percentage/reset fields and opaque codenames.
enum ClaudeQuotaFields {
    static let windowIDs: Set<String> = ["five_hour", "seven_day", "seven_day_oauth_apps", "seven_day_opus", "seven_day_sonnet"]

    static func supportsWindow(_ id: String) -> Bool {
        windowIDs.contains(id) || (id.hasPrefix("model.") && id.count > "model.".count)
    }
}
