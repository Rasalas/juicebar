import XCTest
@testable import JuicebarCore

final class ParsingTests: XCTestCase {
    func testCostUnitsAndUnknownCurrency() throws {
        XCTAssertEqual(try ProviderParsing.costBucket(["results": [["amount": "1234", "currency": "USD"]]], provider: .anthropicAPI), 12.34, accuracy: 0.001)
        XCTAssertEqual(try ProviderParsing.costBucket(["results": [["amount": ["value": 12.34, "currency": "usd"]]]], provider: .openaiAPI), 12.34, accuracy: 0.001)
        XCTAssertThrowsError(try ProviderParsing.costBucket(["results": [["amount": "1234", "currency": "EUR"]]], provider: .anthropicAPI))
        XCTAssertThrowsError(try ProviderParsing.costBucket([:], provider: .openaiAPI))
    }
    func testCodexPrimaryCanBeWeekAndUnknownInventoryDatesStayUnknown() throws {
        let payload: [String: Any] = ["accountId": "a", "rateLimits": ["primary": ["usedPercent": 0.5, "windowDurationMins": 10080, "resetsAt": 1900000000]], "rateLimitResetCredits": ["availableCount": 3, "credits": [["id": "r", "status": "available", "expiresAt": NSNull()]]]]
        let snapshot = try ProviderParsing.codex(payload, configuration: .init(provider: .codex))
        XCTAssertEqual(snapshot.windows.first?.title, tr("Woche"))
        XCTAssertEqual(snapshot.windows.first?.usedPercent, 0.5)
        XCTAssertEqual(snapshot.benefitCount, 3)
        XCTAssertEqual(snapshot.benefits.count, 1)
        XCTAssertNil(snapshot.benefits.first?.expiresAt)
    }
    func testCodexKeepsPersonalBalanceSeparateFromOtherBuckets() throws {
        let payload: [String: Any] = [
            "rateLimits": ["credits": ["balance": "123.456"], "primary": ["usedPercent": 10]],
            "rateLimitsByLimitId": ["codex": ["primary": ["usedPercent": 20], "credits": NSNull()],
                                    "other": ["credits": ["balance": "50"]]]
        ]
        let snapshot = try ProviderParsing.codex(payload, configuration: .init(provider: .codex))
        XCTAssertEqual(snapshot.money.map(\.id), ["codex.credits", "other.credits"])
        XCTAssertEqual(snapshot.money.first?.amount, 123.456)
        XCTAssertEqual(snapshot.windows.map(\.usedPercent), [20])
    }

    func testBooleanIsNotPercentage() {
        XCTAssertNil(JSONValue.number(true))
        XCTAssertNil(JSONValue.number(Double.infinity))
        XCTAssertThrowsError(try ProviderParsing.codex(["rateLimits": ["primary": ["usedPercent": true]]], configuration: .init(provider: .codex)))
    }
    func testClaudeIgnoresUnrecognizedQuotaFields() throws {
        let payload: [String: Any] = ["rate_limits": [
            "five_hour": ["utilization": 3, "resets_at": NSNull()],
            "seven_day": ["utilization": 96, "resets_at": "2030-01-01T00:00:00Z"],
            "iguana_necktie": ["utilization": 0, "resets_at": NSNull()],
            "nimbus_quill": ["utilization": 0, "resets_at": NSNull()],
            "future_internal": ["utilization": 12, "resets_at": "2030-01-01T00:00:00Z"],
            "extra_usage": ["utilization": 50, "resets_at": "2030-01-01T00:00:00Z"],
            "model_scoped": [["display_name": "Fable", "utilization": 32, "resets_at": "2030-01-01T00:00:00Z"]]
        ]]
        let snapshot = try ProviderParsing.claude(payload, configuration: .init(provider: .claude))
        XCTAssertEqual(Set(snapshot.windows.map(\.id)), ["five_hour", "seven_day", "model.Fable"])
        XCTAssertNil(snapshot.windows.first(where: { $0.id == "five_hour" })?.resetsAt)
        XCTAssertEqual(snapshot.windows.first(where: { $0.id == "seven_day" })?.usedPercent, 96)
    }
    func testClaudeDoesNotClaimAutomaticResetInventory() throws {
        let snapshot = try ProviderParsing.claude(["rate_limits": ["five_hour": ["utilization": 22, "resets_at": NSNull()]]], configuration: .init(provider: .claude))
        XCTAssertFalse(snapshot.benefitsChecked)
        XCTAssertNil(snapshot.benefitCount)
        XCTAssertTrue(snapshot.benefits.isEmpty)
        XCTAssertNotNil(snapshot.notice)
    }
    func testGoPercentIsNotFractionAndRollingHasNoPace() throws {
        let snapshot = try ProviderParsing.openCodeGo(["usage": ["rolling": ["percent": 0.5], "weekly": ["percent": 57]]], configuration: .init(provider: .opencodeGo), identity: "a")
        XCTAssertEqual(snapshot.windows.first(where: { $0.id == "rolling" })?.usedPercent, 0.5)
        XCTAssertFalse(snapshot.windows.first(where: { $0.id == "rolling" })!.supportsPace)
        XCTAssertTrue(snapshot.windows.first(where: { $0.id == "weekly" })!.supportsPace)
    }
    func testSchemaBreakIsErrorNotZero() {
        XCTAssertThrowsError(try ProviderParsing.claude(["new_shape": [:]], configuration: .init(provider: .claude)))
        XCTAssertThrowsError(try ProviderParsing.openCodeGo(["usage": ["weekly": ["percent": "unknown"]]], configuration: .init(provider: .opencodeGo), identity: "a"))
    }
    func testPlanMultipliersUseProviderMetadata() throws {
        XCTAssertEqual(PlanLabels.codex("pro"), "Pro 20×")
        XCTAssertEqual(PlanLabels.codex("prolite"), "Pro 5×")
        XCTAssertEqual(PlanLabels.codex("plus"), "Plus")
        XCTAssertEqual(PlanLabels.codex("future_tier"), "Future Tier")
        XCTAssertEqual(PlanLabels.claude("max", tier: "default_claude_max_20x"), "Max 20×")
        XCTAssertEqual(PlanLabels.claude("max", tier: "default_claude_max_5x"), "Max 5×")
        XCTAssertEqual(PlanLabels.claude("pro", tier: "default_claude_max_20x"), "Pro")
        XCTAssertEqual(PlanLabels.claude("max", tier: "custom"), "Max")
        XCTAssertEqual(PlanLabels.claude("Max 20×", tier: nil), "Max 20×")
    }
    func testClaudeFiltersCachedInternalRowsAndRetainsSupportedWindows() throws {
        let supported = ["five_hour", "seven_day", "seven_day_oauth_apps", "seven_day_opus", "seven_day_sonnet"]
        let limits = Dictionary(uniqueKeysWithValues: supported.map { ($0, ["utilization": 0, "resets_at": NSNull()] as [String: Any]) })
        let snapshot = try ProviderParsing.claude(["rate_limits": limits], configuration: .init(provider: .claude))
        XCTAssertEqual(Set(snapshot.windows.map(\.id)), Set(supported))
        let cached = snapshot.windows + ["nimbus_quill", "iguana_necktie", "future_internal", "model.Fable"].map {
            QuotaWindow(id: $0, title: $0, usedPercent: 0)
        }
        XCTAssertEqual(Set(QuotaOrder.visibleWindows(cached, provider: .claude).map(\.id)), Set(supported + ["model.Fable"]))
        XCTAssertEqual(QuotaOrder.visibleWindows(cached, provider: .codex).count, cached.count)
        XCTAssertThrowsError(try ProviderParsing.claude(["rate_limits": ["iguana_necktie": ["utilization": 0, "resets_at": NSNull()]]], configuration: .init(provider: .claude)))
    }
    func testHTTPResponseLimitAndShape() throws {
        XCTAssertEqual(try HTTPTransport.decode(Data(#"{"used": 1}"#.utf8))["used"] as? Int, 1)
        XCTAssertThrowsError(try HTTPTransport.decode(Data(#"[1]"#.utf8))) { XCTAssertEqual($0 as? ProviderFailure, .invalidData(tr("Unbekanntes Antwortformat. Adapter aktualisieren."))) }
        let oversized = Data(#"{"pad": ""#.utf8) + Data(repeating: 0x61, count: HTTPTransport.maximumBytes) + Data(#""}"#.utf8)
        XCTAssertThrowsError(try HTTPTransport.decode(oversized)) { XCTAssertEqual($0 as? ProviderFailure, .invalidData(tr("Die Anbieterantwort ist zu groß."))) }
    }

    func testAccountsSharingOneLoginAreReported() {
        let main = AccountConfiguration(id: "main", provider: .claude)
        var work = AccountConfiguration(id: "work", provider: .claude, profileDirectory: "~/.claude_work")
        let codex = AccountConfiguration(id: "cx", provider: .codex)
        func snapshots(work identity: String) -> [String: AccountSnapshot] {
            ["main": .init(configurationID: "main", identity: "login-a", source: "test"),
             "work": .init(configurationID: "work", identity: identity, source: "test"),
             "cx": .init(configurationID: "cx", identity: "login-a", source: "test")]
        }
        func shared(_ account: AccountConfiguration, _ snapshots: [String: AccountSnapshot]) -> [String] {
            guard case .shared(let others)? = AccountIdentity.loginIssue(for: account, accounts: [main, work, codex], snapshots: snapshots) else { return [] }
            return others.map(\.id)
        }
        XCTAssertEqual(shared(main, snapshots(work: "login-a")), ["work"])
        XCTAssertEqual(shared(work, snapshots(work: "login-a")), ["main"])
        XCTAssertEqual(shared(codex, snapshots(work: "login-a")), [])
        XCTAssertEqual(shared(main, snapshots(work: "login-b")), [])
        XCTAssertEqual(shared(work, snapshots(work: AccountIdentity.fallback(for: work))), [])
        XCTAssertEqual(shared(main, [:]), [])
        work.enabled = false
        XCTAssertEqual(shared(main, snapshots(work: "login-a")), [])
        XCTAssertEqual(shared(work, snapshots(work: "login-a")), [])
    }

    func testExpectedEmailRevealsWrongLogin() throws {
        let main = AccountConfiguration(id: "main", provider: .codex)
        var work = AccountConfiguration(id: "work", provider: .codex, loginEmail: " Work@Example.invalid ")
        func read(_ account: AccountConfiguration, _ email: String?) throws -> AccountSnapshot {
            try ProviderParsing.codex(["rateLimits": ["primary": ["usedPercent": 10]]], configuration: account, account: ["account": email.map { ["email": $0] } ?? [:]])
        }
        func issue(_ account: AccountConfiguration, main mainEmail: String, work workEmail: String?) throws -> LoginIssue? {
            AccountIdentity.loginIssue(for: account, accounts: [main, work], snapshots: ["main": try read(main, mainEmail), "work": try read(work, workEmail)])
        }
        XCTAssertNil(try issue(work, main: "me@example.invalid", work: "work@example.invalid"))
        XCTAssertEqual(try issue(work, main: "me@example.invalid", work: "me@example.invalid"), .unexpected("Work@Example.invalid"))
        XCTAssertNil(try issue(work, main: "me@example.invalid", work: nil), "An unreadable login proves nothing")
        // The profile with the confirmed login is fine; only the other one is flagged.
        XCTAssertNil(try issue(work, main: "work@example.invalid", work: "work@example.invalid"))
        XCTAssertEqual(try issue(main, main: "work@example.invalid", work: "work@example.invalid"), .shared([work]))
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(read(work, "work@example.invalid")), as: UTF8.self).contains("work@"))
        work.loginEmail = "  "
        XCTAssertNil(work.expectedLogin)
    }

    func testUnreadableLoginKeepsKnownIdentityAndHistory() throws {
        let codex = AccountConfiguration(id: "cx", provider: .codex)
        let limits: [String: Any] = ["rateLimits": ["primary": ["usedPercent": 10]]]
        let known = try ProviderParsing.codex(limits, configuration: codex, account: ["account": ["email": "first@example.invalid"]])
        let unnamed = try ProviderParsing.codex(limits, configuration: codex)
        let other = try ProviderParsing.codex(limits, configuration: codex, account: ["account": ["email": "second@example.invalid"]])
        XCTAssertEqual(unnamed.identity, AccountIdentity.fallback(for: codex))
        XCTAssertNotEqual(known.identity, unnamed.identity)

        let kept = AccountIdentity.reconcile(unnamed, previous: known, configuration: codex)
        XCTAssertEqual(kept.snapshot.identity, known.identity)
        XCTAssertFalse(kept.switchedLogin)
        let named = AccountIdentity.reconcile(known, previous: unnamed, configuration: codex)
        XCTAssertEqual(named.snapshot.identity, known.identity)
        XCTAssertFalse(named.switchedLogin)
        XCTAssertTrue(AccountIdentity.reconcile(other, previous: known, configuration: codex).switchedLogin)
        XCTAssertFalse(AccountIdentity.reconcile(unnamed, previous: nil, configuration: codex).switchedLogin)

        let claude = AccountConfiguration(id: "cl", provider: .claude)
        let fallback = try ProviderParsing.claude(["rate_limits": ["five_hour": ["utilization": 1, "resets_at": NSNull()]]], configuration: claude)
        var login = fallback; login.identity = "claude-login"
        XCTAssertEqual(fallback.identity, AccountIdentity.fallback(for: claude))
        XCTAssertEqual(AccountIdentity.reconcile(fallback, previous: login, configuration: claude).snapshot.identity, "claude-login")
    }
}
