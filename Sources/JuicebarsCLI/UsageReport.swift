import Foundation
import JuicebarCore

/// Export only quota data, never raw snapshots, provider strings, reset IDs or account details.
struct UsageReport {
    let source: String
    let freshness: String
    let observedAt: Date?
    let ageSeconds: Int?
    let error: String?
    let retryAt: Date?
    let balance: Double?
    let limits: [QuotaWindow]
    let availableCount: Int?
    let expirations: [Date?]
    let details: String
    private let now: Date

    init(_ cache: CodexUsageCache, source: String = "cache", error: String? = nil, now: Date = Date()) {
        self.now = now
        self.source = source
        let snapshot = cache.snapshot
        freshness = snapshot.map { $0.isFresh(at: now) ? "fresh" : "stale" } ?? "missing"
        observedAt = snapshot?.observedAt
        ageSeconds = observedAt.flatMap { Int(exactly: now.timeIntervalSince($0).rounded(.down)) }
        self.error = error ?? cache.failure?.reason.rawValue
        retryAt = cache.failure.flatMap { $0.retryAt > now ? $0.retryAt : nil }
        balance = snapshot?.money.first { $0.id == "codex.credits" && $0.currency == "Credits" && !$0.isEstimate }?.amount
        limits = QuotaOrder.visibleWindows(snapshot?.windows ?? [], provider: .codex)
        let reported = snapshot?.benefitCount
        let available = (snapshot?.benefits ?? []).filter { !$0.isManual && $0.status == .available && $0.count > 0 }
        let current = available.filter { ($0.expiresAt ?? .distantFuture) > now }
        let inconsistent = current.count != available.count || (reported.map { $0 < current.count } ?? false)
        availableCount = inconsistent ? nil : reported
        expirations = current.map(\.expiresAt).sorted { ($0 ?? .distantFuture) < ($1 ?? .distantFuture) }
        if inconsistent { details = "stale" }
        else if snapshot?.benefitsChecked != true { details = "missing" }
        else if reported != current.count || expirations.contains(nil) { details = "partial" }
        else { details = "complete" }
    }

    var exitCode: Int32 { error == nil && observedAt != nil ? 0 : 1 }

    private func stale(_ window: QuotaWindow) -> Bool {
        freshness != "fresh" || (window.resetsAt ?? .distantFuture) <= now
    }

    func json() throws -> String {
        let iso = ISO8601DateFormatter()
        func date(_ value: Date?) -> Any { value.map(iso.string) as Any }
        let windows: [[String: Any]] = limits.map {
            ["kind": $0.kind.rawValue, "durationSeconds": $0.duration as Any, "usedPercent": $0.usedPercent,
             "remainingPercent": max(0, 100 - $0.usedPercent), "resetsAt": date($0.resetsAt), "stale": stale($0)]
        }
        let resets: [String: Any] = ["availableCount": availableCount as Any, "details": details,
                                     "available": expirations.map { ["expiresAt": date($0)] }]
        // Preserve the same decimal representation as text when jq prints the balance.
        let credits = balance.flatMap { Decimal(string: String($0), locale: Locale(identifier: "en_US_POSIX")) }
        let object: [String: Any] = [
            "provider": "codex", "source": source, "freshness": freshness, "observedAt": date(observedAt),
            "ageSeconds": ageSeconds as Any, "error": error as Any, "retryAt": date(retryAt),
            "credits": ["balance": credits as Any, "unit": "Credits"],
            "limits": windows.isEmpty ? NSNull() : windows as Any, "resets": resets
        ]
        return String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
    }

    func text() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        func date(_ value: Date?) -> String { value.map(formatter.string) ?? "unknown" }
        func number(_ value: Double) -> String { Int(exactly: value).map(String.init) ?? String(value) }
        var lines = ["Codex · \(source) · \(freshness)"]
        if let ageSeconds { lines.append("Observed \(date(observedAt)) (age \(ageSeconds)s)") }
        if let error {
            let message: String
            switch error {
            case "appUnavailable": message = "The running Juicebars app did not respond. Check its version."
            case "authentication": message = "Check your Codex login."
            case "missingExecutable": message = "Codex CLI not found. Check the path in Juicebars."
            case "rateLimited", "cooldown": message = "Provider cooldown active."
            case "storage": message = "Could not read or save the local cache."
            default: message = error
            }
            lines.append("Refresh failed · " + message + (retryAt.map { " Retry after \(date($0))" } ?? ""))
        }
        lines.append("Credit balance  " + (balance.map { number($0) + " Credits" } ?? "unknown"))
        if limits.isEmpty { lines.append("Limits          unknown") }
        for window in limits {
            let duration = window.duration.map { $0 >= 3600 ? number($0 / 3600) + "h" : number($0 / 60) + "m" }
            let name = window.kind == .weekly ? "Weekly" : duration ?? "Limit"
            lines.append("\(name)  \(number(window.usedPercent))% used · resets \(date(window.resetsAt))" + (stale(window) ? " · stale" : ""))
        }
        lines.append("Free resets     \(availableCount.map(String.init) ?? "unknown") · details \(details)")
        for expiry in expirations { lines.append("  Expires \(date(expiry))") }
        return lines.joined(separator: "\n")
    }
}
