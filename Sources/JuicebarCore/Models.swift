import Foundation

public enum ProviderKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case codex, claude, antigravity, devin, opencodeGo, opencodeZen, openrouter, anthropicAPI, openaiAPI
    public var id: String { rawValue }
    public var shortLabel: String {
        switch self {
        case .codex: "CX"
        case .claude: "CL"
        case .antigravity: "AG"
        case .devin: "DV"
        case .opencodeGo: "GO"
        case .opencodeZen: "ZE"
        case .openrouter: "OR"
        case .anthropicAPI: "AN"
        case .openaiAPI: "OA"
        }
    }
    public var name: String {
        switch self {
        case .codex: return "Codex"
        case .claude: return "Claude"
        case .antigravity: return "Antigravity"
        case .devin: return "Devin"
        case .opencodeGo: return "OpenCode Go"
        case .opencodeZen: return "OpenCode Zen"
        case .openrouter: return "OpenRouter"
        case .anthropicAPI: return "Anthropic API"
        case .openaiAPI: return "OpenAI API"
        }
    }
    public var symbol: String {
        switch self {
        case .codex: return "terminal"
        case .claude: return "sun.max"
        case .antigravity: return "sparkles"
        case .devin: return "waveform"
        case .opencodeGo, .opencodeZen: return "chevron.left.forwardslash.chevron.right"
        default: return "key.horizontal"
        }
    }
    public var accountURL: URL {
        let address = switch self {
        case .codex: "https://chatgpt.com/codex/settings/usage"
        case .claude: "https://claude.ai/settings/usage"
        case .antigravity: "https://antigravity.google/docs/cli/commands/usage/"
        case .devin: "https://app.devin.ai/settings/plans"
        case .opencodeGo, .opencodeZen: "https://opencode.ai/console/"
        case .openrouter: "https://openrouter.ai/settings/credits"
        case .anthropicAPI: "https://platform.claude.com/settings/usage"
        case .openaiAPI: "https://platform.openai.com/usage"
        }
        return URL(string: address)!
    }
    public var needsKey: Bool {
        switch self {
        case .codex, .claude, .antigravity, .devin, .opencodeZen: false
        default: true
        }
    }
    public var keyHelp: String {
        switch self {
        case .openaiAPI: return tr("Admin-Key zum Lesen der Organisationskosten. Ein normaler Modell-Key reicht nicht.")
        case .anthropicAPI: return tr("Admin-Key zum Lesen der Organisationskosten. Das Claude-Abo wird separat angezeigt.")
        case .opencodeGo, .opencodeZen: return tr("OpenCode-Key. Alternativ den vorhandenen lokalen OpenCode-Login verwenden.")
        case .openrouter: return tr("Management-Key für kontoweites Guthaben.")
        default: return tr("Die Anmeldung bleibt bei der installierten CLI.")
        }
    }
}

public struct AccountConfiguration: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var provider: ProviderKind
    public var label: String
    public var enabled: Bool
    public var executablePath: String
    public var profileDirectory: String
    public var monthlyBudget: Double?
    public var useLocalCredentials: Bool
    public var workSchedule: WorkSchedule?
    /// Email the user expects this CLI profile to be signed in with.
    public var loginEmail: String?
    public init(id: String = UUID().uuidString, provider: ProviderKind, label: String = "", enabled: Bool = true,
                executablePath: String = "", profileDirectory: String = "", monthlyBudget: Double? = nil,
                useLocalCredentials: Bool = true, workSchedule: WorkSchedule? = nil, loginEmail: String? = nil) {
        self.id = id; self.provider = provider; self.label = label; self.enabled = enabled
        self.executablePath = executablePath; self.profileDirectory = profileDirectory
        self.monthlyBudget = monthlyBudget; self.useLocalCredentials = useLocalCredentials
        self.workSchedule = workSchedule; self.loginEmail = loginEmail
    }
    public var expectedLogin: String? {
        guard let email = loginEmail?.trimmingCharacters(in: .whitespacesAndNewlines), !email.isEmpty else { return nil }
        return email
    }
    public var displayName: String { label.isEmpty ? provider.name : label }
}

public enum QuotaLimitKind: String, Codable, Sendable {
    case short, weekly, monthly, unknown

    static func legacy(id: String, duration: TimeInterval?) -> Self {
        if id == "budget" || id == "monthly" { return .monthly }
        if id == "rolling" || id == "five_hour" || id == "claude.five_hour" { return .short }
        if id == "weekly" || id == "seven_day" || id.hasPrefix("seven_day_") || id == "claude.seven_day" || id.hasPrefix("model.") { return .weekly }
        if let duration = QuotaNumbers.duration(duration) {
            if abs(duration - 604800) <= 3600 { return .weekly }
            if duration < 86400 { return .short }
        }
        return .unknown
    }
}
public enum QuotaScope: String, Codable, Sendable {
    case account, model, app, unknown

    static func legacy(id: String) -> Self {
        if id.hasPrefix("model.") || ["seven_day_opus", "seven_day_sonnet"].contains(id) { return .model }
        if id == "seven_day_oauth_apps" { return .app }
        if ["short", "week", "five_hour", "seven_day", "claude.five_hour", "claude.seven_day", "rolling", "weekly", "monthly", "budget"].contains(id)
            || id.hasSuffix(".primary") || id.hasSuffix(".secondary") { return .account }
        return .unknown
    }
}

public struct QuotaWindow: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var usedPercent: Double
    public var resetsAt: Date?
    /// Stable reset identity carried between polls; resetsAt remains the provider display value.
    public var periodAnchor: Date?
    public var legacyWarningPeriod: String?
    public var duration: TimeInterval?
    public var supportsPace: Bool
    public var kind: QuotaLimitKind
    public var scope: QuotaScope
    public init(id: String, title: String, usedPercent: Double, resetsAt: Date? = nil,
                duration: TimeInterval? = nil, supportsPace: Bool = true, kind: QuotaLimitKind? = nil, scope: QuotaScope? = nil) {
        self.id = id; self.title = title; self.usedPercent = usedPercent
        self.resetsAt = QuotaNumbers.date(resetsAt); self.periodAnchor = nil; self.legacyWarningPeriod = nil
        self.duration = QuotaNumbers.duration(duration); self.supportsPace = supportsPace
        self.kind = kind ?? .legacy(id: id, duration: self.duration); self.scope = scope ?? .legacy(id: id)
    }
    enum CodingKeys: String, CodingKey {
        case id, title, usedPercent, resetsAt, periodAnchor, legacyWarningPeriod, duration, supportsPace, kind, scope
    }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let used = try values.decode(Double.self, forKey: .usedPercent)
        guard QuotaNumbers.isPercent(used) else {
            throw DecodingError.dataCorruptedError(forKey: .usedPercent, in: values, debugDescription: "Invalid quota percentage")
        }
        self.init(id: try values.decode(String.self, forKey: .id), title: try values.decode(String.self, forKey: .title),
                  usedPercent: used, resetsAt: try values.decodeIfPresent(Date.self, forKey: .resetsAt),
                  duration: try values.decodeIfPresent(Double.self, forKey: .duration),
                  supportsPace: try values.decode(Bool.self, forKey: .supportsPace),
                  kind: try values.decodeIfPresent(QuotaLimitKind.self, forKey: .kind),
                  scope: try values.decodeIfPresent(QuotaScope.self, forKey: .scope))
        periodAnchor = QuotaNumbers.date(try values.decodeIfPresent(Date.self, forKey: .periodAnchor))
        legacyWarningPeriod = try values.decodeIfPresent(String.self, forKey: .legacyWarningPeriod)
    }
    public var hasValidUsage: Bool { QuotaNumbers.isPercent(usedPercent) }
    public func idealPercent(at date: Date) -> Double? {
        guard hasValidUsage, supportsPace, let duration = QuotaNumbers.duration(duration), let resetsAt = QuotaNumbers.date(resetsAt), resetsAt > date else { return nil }
        return min(100, max(0, 100 * (1 - resetsAt.timeIntervalSince(date) / duration)))
    }
    /// When the even-pace target catches up with usage that is ahead of it, assuming no further use.
    public func paceRecovery(at date: Date) -> Date? {
        guard let ideal = idealPercent(at: date), usedPercent > ideal, let duration, let resetsAt else { return nil }
        return resetsAt.addingTimeInterval(-duration * (1 - min(usedPercent, 100) / 100))
    }
}

/// Reset timestamps may vary by fractions of a second between provider polls.
public enum QuotaPeriod {
    public static func matches(window: QuotaWindow, snapshot: AccountSnapshot,
                               otherWindow: QuotaWindow, otherSnapshot: AccountSnapshot) -> Bool {
        guard snapshot.configurationID == otherSnapshot.configurationID,
              snapshot.identity == otherSnapshot.identity, window.id == otherWindow.id,
              window.hasValidUsage, otherWindow.hasValidUsage, window.kind == otherWindow.kind, window.scope == otherWindow.scope,
              window.duration == otherWindow.duration else { return false }
        switch (window.resetsAt, otherWindow.resetsAt) {
        case let (reset?, otherReset?):
            let latestObservation = max(snapshot.observedAt, otherSnapshot.observedAt)
            guard min(reset, otherReset) > latestObservation else { return false }
            if let anchor = window.periodAnchor, let otherAnchor = otherWindow.periodAnchor {
                return anchor == otherAnchor
            }
            // Compare with the persisted anchor as well as the latest poll. Adjacent
            // one-second changes must not accumulate into a different reset window.
            let anchor = window.periodAnchor ?? otherWindow.periodAnchor
            if let anchor, max(abs(reset.timeIntervalSince(anchor)), abs(otherReset.timeIntervalSince(anchor))) > 1 {
                return false
            }
            return abs(reset.timeIntervalSince(otherReset)) <= 1
        case (nil, nil): return true
        default: return false
        }
    }

    /// Persist the original period identity so history eviction cannot repeat warnings.
    public static func normalizing(_ snapshot: AccountSnapshot, previous: AccountSnapshot?) -> AccountSnapshot {
        var result = snapshot
        let previousWindows = Dictionary((previous?.windows ?? []).map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        for index in result.windows.indices {
            let window = result.windows[index]
            if let previous, previous.observedAt <= snapshot.observedAt,
               let oldWindow = previousWindows[window.id],
               matches(window: window, snapshot: snapshot, otherWindow: oldWindow, otherSnapshot: previous) {
                result.windows[index].periodAnchor = oldWindow.periodAnchor ?? oldWindow.resetsAt
                result.windows[index].legacyWarningPeriod = oldWindow.legacyWarningPeriod
                if oldWindow.periodAnchor == nil {
                    result.windows[index].legacyWarningPeriod = oldWindow.resetsAt.map { QuotaNumbers.integerText(($0.timeIntervalSince1970 / 60).rounded()) } ?? "unknown-period"
                }
            } else {
                result.windows[index].periodAnchor = window.periodAnchor ?? window.resetsAt
            }
        }
        return result
    }

    public static func key(window: QuotaWindow, snapshot: AccountSnapshot) -> String {
        let reset = (window.periodAnchor ?? window.resetsAt).map { String($0.timeIntervalSince1970) } ?? "unknown-period"
        let duration = window.duration.map(String.init(describing:)) ?? "unknown-duration"
        return "\(snapshot.configurationID)|\(snapshot.identity)|\(window.id)|\(duration)|\(reset)"
    }
}

public enum BenefitStatus: String, Codable, Sendable { case available, used, expired, paused, unknown }
public struct ResetBenefit: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var scope: String
    public var count: Int
    public var expiresAt: Date?
    public var status: BenefitStatus
    public var isManual: Bool
    public init(id: String, title: String, scope: String, count: Int = 1, expiresAt: Date? = nil,
                status: BenefitStatus = .available, isManual: Bool = false) {
        self.id = id; self.title = title; self.scope = scope; self.count = count
        self.expiresAt = expiresAt; self.status = status; self.isManual = isManual
    }
}

public struct MoneyMetric: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var amount: Double
    public var currency: String
    public var isEstimate: Bool
    public init(id: String, title: String, amount: Double, currency: String = "USD", isEstimate: Bool = false) {
        self.id = id; self.title = title; self.amount = amount; self.currency = currency; self.isEstimate = isEstimate
    }
}

public struct UsageDay: Identifiable, Codable, Equatable, Sendable {
    public var day: Date
    public var tokens: Double
    public var cost: Double?
    public var id: Date { day }
    public init(day: Date, tokens: Double, cost: Double? = nil) { self.day = day; self.tokens = tokens; self.cost = cost }
}

public struct AccountSnapshot: Codable, Equatable, Sendable {
    public var configurationID: String
    public var identity: String
    public var plan: String
    public var observedAt: Date
    public var source: String
    public var windows: [QuotaWindow]
    public var benefits: [ResetBenefit]
    public var benefitCount: Int?
    public var benefitsChecked: Bool
    public var money: [MoneyMetric]
    public var dailyUsage: [UsageDay]
    public var notice: String?
    /// Hash of the signed-in email, never the address itself.
    public var loginKey: String?
    public init(configurationID: String, identity: String, plan: String = "", observedAt: Date = Date(),
                source: String, windows: [QuotaWindow] = [], benefits: [ResetBenefit] = [], benefitCount: Int? = nil,
                benefitsChecked: Bool = false, money: [MoneyMetric] = [], dailyUsage: [UsageDay] = [], notice: String? = nil) {
        self.configurationID = configurationID; self.identity = identity; self.plan = plan; self.observedAt = observedAt
        self.source = source; self.windows = windows; self.benefits = benefits; self.benefitCount = benefitCount
        self.benefitsChecked = benefitsChecked; self.money = money; self.dailyUsage = dailyUsage; self.notice = notice
    }
    // Unchanged quotas are polled less often; the longest interval still counts as current.
    public func isFresh(at now: Date, maximumAge: TimeInterval = AccountRefreshPolicy.maximumInterval + 120) -> Bool {
        let age = now.timeIntervalSince(observedAt)
        return age >= -60 && age <= maximumAge
    }
}

public struct MonitorSettings: Codable, Equatable, Sendable {
    public var refreshSeconds: Double = 300
    public var threshold: Double = 50
    public var thresholdEnabled = true
    public var paceEnabled = true
    public var paceBuffer: Double = 10
    public var forecastEnabled = true
    public var forecastHours: Double = 2
    public var expiryEnabled = true
    public var expiryHours: [Double] = [72, 24, 3]
    public var notificationsEnabled = false
    public var soundEnabled = true
    public var quietEnabled = true
    public var quietStart = 22
    public var quietEnd = 8
    public var snoozedUntil: Date?
    public var selectedTrayAccount: String?
    public var selectedTrayWindow: String?
    // Optional fields preserve decoding of preferences written before these options existed.
    public var quotaDisplay: QuotaDisplay?
    public var trayStyle: TrayStyle?
    public var trayLimitVisibility: [String: [String: Bool]]?
    public var trayLimitModes: [String: TrayLimitMode]?
    public func trayLimitMode(for accountID: String) -> TrayLimitMode { trayLimitModes?[accountID] ?? .individual }
    public mutating func setTrayLimitMode(_ mode: TrayLimitMode, for accountID: String) {
        var modes = trayLimitModes ?? [:]
        modes[accountID] = mode == .individual ? nil : mode
        trayLimitModes = modes.isEmpty ? nil : modes
    }
    public var automaticallyShowNewTrayLimits: Bool?
    public var showsNewTrayLimits: Bool { automaticallyShowNewTrayLimits ?? true }
    public func showsTrayLimit(account: AccountConfiguration, windowID: String) -> Bool {
        if let visible = trayLimitVisibility?[account.id]?[windowID] { return visible }
        if account.provider == .claude && windowID == "nimbus_quill" { return false }
        return showsNewTrayLimits
    }
    public mutating func setTrayLimit(accountID: String, windowID: String, visible: Bool) {
        var visibility = trayLimitVisibility ?? [:]
        visibility[accountID, default: [:]][windowID] = visible
        trayLimitVisibility = visibility
    }
    public mutating func setNewTrayLimitsVisible(_ visible: Bool, accounts: [AccountConfiguration], snapshots: [String: AccountSnapshot]) {
        // Preserve current choices; the switch only changes the policy for future discoveries.
        for account in accounts {
            for window in snapshots[account.id]?.windows ?? [] {
                let current = showsTrayLimit(account: account, windowID: window.id)
                setTrayLimit(accountID: account.id, windowID: window.id, visible: current)
            }
        }
        automaticallyShowNewTrayLimits = visible
    }
    public var displayMode: QuotaDisplay { quotaDisplay ?? .remaining }
    public var menuStyle: TrayStyle { trayStyle ?? .lines }
    public init() {}
    /// 90 s was the old default, so a stored 90 most likely was never chosen.
    public mutating func migrateLegacyRefreshDefault() {
        if refreshSeconds == 90 { refreshSeconds = MonitorSettings().refreshSeconds }
    }
    public func isQuiet(at now: Date, calendar: Calendar = .current) -> Bool {
        if let snoozedUntil, now < snoozedUntil { return true }
        guard quietEnabled, quietStart != quietEnd else { return false }
        let h = calendar.component(.hour, from: now)
        return quietStart < quietEnd ? (h >= quietStart && h < quietEnd) : (h >= quietStart || h < quietEnd)
    }
}

public enum ProviderFailure: Error, LocalizedError, Equatable {
    case missingExecutable(String), authentication, unsupported(String), invalidData(String), timedOut, rateLimited(TimeInterval), network, unavailable(String), needsSetup(String)
    public var errorDescription: String? {
        switch self {
        case .missingExecutable(let name): return tr("{0} wurde nicht gefunden. Pfad unter Konten einstellen.", name)
        case .authentication: return tr("Anmeldung fehlt oder ist abgelaufen. Beim Anbieter erneut anmelden.")
        case .unsupported(let detail), .invalidData(let detail), .unavailable(let detail), .needsSetup(let detail): return detail
        case .timedOut: return tr("Die Abfrage hat zu lange gedauert. Der letzte Stand bleibt sichtbar.")
        case .rateLimited: return tr("Der Anbieter begrenzt die Abfragen. Juicebars wartet vor dem nächsten Versuch.")
        case .network: return tr("Verbindung nicht möglich. Juicebars versucht es später erneut.")
        }
    }
}
