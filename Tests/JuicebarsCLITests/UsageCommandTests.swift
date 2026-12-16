import XCTest
import JuicebarCore
@testable import JuicebarsCLI

private actor FixtureProvider: UsageProvider {
    private var calls = [AccountConfiguration]()
    let failure: ProviderFailure?
    init(_ failure: ProviderFailure? = nil) { self.failure = failure }
    func read(configuration: AccountConfiguration, includeHistory: Bool) async throws -> AccountSnapshot {
        calls.append(configuration)
        XCTAssertFalse(includeHistory)
        try await Task.sleep(for: .milliseconds(100))
        if let failure { throw failure }
        return try observation(configuration)
    }
    func verify(_ expected: [AccountConfiguration], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(calls, expected, file: file, line: line)
    }
}

private func observation(_ account: AccountConfiguration, at date: Date = Date()) throws -> AccountSnapshot {
    try ProviderParsing.codex([
        "accountId": "PRIVATE-ID",
        "rateLimitsByLimitId": [
            "another": ["credits": ["balance": "9999"]],
            "codex": ["credits": ["balance": "12345.922297"], "limitName": "PRIVATE-LABEL",
                      "primary": ["usedPercent": 0.5, "windowDurationMins": 300, "resetsAt": date.timeIntervalSince1970 + 300],
                      "secondary": ["usedPercent": 77, "windowDurationMins": 10080]]
        ],
        "rateLimitResetCredits": ["availableCount": 3, "credits": [
            ["id": "PRIVATE-1", "status": "available", "expiresAt": date.timeIntervalSince1970 + 86400],
            ["id": "PRIVATE-2", "status": "available", "expiresAt": NSNull()],
            ["id": "PRIVATE-3", "status": "redeemed"]
        ]]
    ], configuration: account, now: date)
}

final class UsageCommandTests: XCTestCase {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("usage-\(UUID())")
    let account = AccountConfiguration(id: "PRIVATE-account", provider: .codex, label: "Personal",
                                       executablePath: "/PRIVATE-codex", profileDirectory: "/PRIVATE-profile")
    private let provider = FixtureProvider()
    let old = Date().addingTimeInterval(-3600)

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
    }

    private func seed(_ date: Date? = nil) throws -> HistoryDatabase {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let db = try HistoryDatabase(path: HistoryDatabase.file(in: directory).path)
        try db.write([account], key: "accounts")
        if let date { try db.save(observation(account, at: date)) }
        return db
    }

    private func run(_ flags: [String] = [], running: Bool = false, using custom: FixtureProvider? = nil) async throws -> UsageReport {
        try await UsageCommand(["usage", "--provider", "codex"] + flags).run(directory: directory, provider: custom ?? provider,
            runningApp: { running ? 123 : nil }, request: { _, _ in XCTFail("Unexpected app refresh"); return .failed })
    }

    func testRunningAppNeverFetchesEvenWithMissingOrStaleCache() async throws {
        let db = try seed()
        let missing = try await run(running: true)
        XCTAssertEqual(missing.freshness, "missing")
        XCTAssertEqual(missing.exitCode, 1)
        try db.save(observation(account, at: old))
        for _ in 0..<3 {
            let report = try await run(running: true)
            XCTAssertEqual(report.freshness, "stale")
            XCTAssertEqual(report.balance, 12345.922297)
            XCTAssertEqual(report.availableCount, 3)
            XCTAssertTrue(report.text().contains("stale"))
        }
        await provider.verify([])
    }

    func testOfflineNeverCreatesStorageOrReadsProviderAndConflictFails() async throws {
        XCTAssertThrowsError(try UsageCommand(["usage", "--offline", "--refresh"])) {
            XCTAssertEqual($0 as? UsageCommand.Problem, .conflicting)
        }
        for args in [["--provider", "other"], ["--format", "xml"], ["--format"], ["--account", "--offline"], ["--consume"]] {
            XCTAssertThrowsError(try UsageCommand(["usage"] + args))
        }
        let missing = try await run(["--offline"])
        XCTAssertEqual(missing.freshness, "missing")
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        _ = try seed(old)
        let stale = try await run(["--offline"])
        XCTAssertEqual(stale.freshness, "stale")
        await provider.verify([])
    }

    func testFreshCacheReadIsLocalAndJSONIsRedacted() async throws {
        let db = try seed(Date())
        let reader = try HistoryDatabase(path: HistoryDatabase.file(in: directory).path, readOnly: true)
        XCTAssertThrowsError(try reader.write(0, key: "must-not-write"))
        for _ in 0..<2 {
            let report = try await run(["--source", "oauth", "--format", "json"])
            XCTAssertEqual(report.exitCode, 0)
            let json = try report.json()
            XCTAssertFalse((json + report.text()).contains("PRIVATE"))
            XCTAssertTrue(json.contains("\"balance\":12345.922297,"))
            let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
            XCTAssertEqual(root["freshness"] as? String, "fresh")
            XCTAssertEqual(root["source"] as? String, "cache")
            XCTAssertTrue((root["observedAt"] as? String)?.hasSuffix("Z") == true)
            XCTAssertEqual((root["credits"] as? [String: Any])?["balance"] as? Double, 12345.922297)
            let limits = try XCTUnwrap(root["limits"] as? [[String: Any]])
            XCTAssertEqual(limits.first?["remainingPercent"] as? Double, 99.5)
            XCTAssertTrue(limits.last?["resetsAt"] is NSNull)
            let resets = try XCTUnwrap(root["resets"] as? [String: Any])
            XCTAssertEqual(resets["availableCount"] as? Int, 3)
            XCTAssertEqual(resets["details"] as? String, "partial")
            let details = try XCTUnwrap(resets["available"] as? [[String: Any]])
            XCTAssertEqual(details.count, 2)
            XCTAssertTrue(details[0]["expiresAt"] is String)
            XCTAssertTrue(details[1]["expiresAt"] is NSNull)
        }
        XCTAssertEqual(try db.history(account: account.id).count, 1)
        await provider.verify([])
    }

    func testClosedAppFetchesOnceOnFirstRunThenUsesCache() async throws {
        let first = try await run()
        let second = try await run()
        XCTAssertEqual(first.source, "provider")
        XCTAssertEqual(first.observedAt, second.observedAt)
        XCTAssertEqual(second.source, "cache")
        XCTAssertEqual(second.availableCount, 3)
        await provider.verify([AccountConfiguration(id: "default-codex", provider: .codex)])
    }

    func testStaleRefreshKeepsHistoryAndForceCoalesces() async throws {
        let db = try seed()
        var previous = try observation(account, at: old)
        previous.dailyUsage = [UsageDay(day: old, tokens: 100)]
        try db.save(previous)
        async let first = run()
        async let second = run()
        let reports = try await [first, second]
        XCTAssertEqual(reports.first?.observedAt, reports.last?.observedAt)
        XCTAssertEqual(reports.first?.freshness, "fresh")
        await provider.verify([account])
        async let one = run(["--refresh"])
        async let two = run(["--refresh"])
        let forced = try await [one, two]
        XCTAssertEqual(forced.first?.observedAt, forced.last?.observedAt)
        XCTAssertNotEqual(reports.first?.observedAt, forced.first?.observedAt)
        await provider.verify([account, account])
        let rows = try db.history(account: account.id)
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows.last?.dailyUsage, previous.dailyUsage)
        XCTAssertEqual(rows.last?.benefitCount, 3)
        XCTAssertEqual(rows.last?.money, previous.money)
    }

    func testRunningRefreshDelegatesAndReopensDatabase() async throws {
        let before = Date().addingTimeInterval(-5)
        let db = try seed(before)
        let updated = Date()
        let report = try await UsageCommand(["usage", "--refresh"]).run(directory: directory, provider: provider,
            runningApp: { 123 }, request: { pid, id in
                XCTAssertEqual(pid, 123)
                XCTAssertEqual(id, UsageRefreshRequest.key(id: self.account.id, observedAt: before))
                try! db.save(observation(self.account, at: updated))
                return .updated
            })
        XCTAssertEqual(report.observedAt, updated)
        XCTAssertEqual(report.exitCode, 0)
        await provider.verify([])
    }

    func testFailureRetainsLastGoodReadingAndRateLimitSurvivesNextProcess() async throws {
        let db = try seed(old)
        let failing = FixtureProvider(.rateLimited(120))
        for flags in [[], ["--refresh"], ["--offline"]] {
            let report = try await run(flags, using: failing)
            XCTAssertEqual(report.exitCode, 1)
            XCTAssertEqual(report.error, "rateLimited")
            XCTAssertNotNil(report.retryAt)
            XCTAssertEqual(report.observedAt, old)
            XCTAssertEqual(report.availableCount, 3)
            XCTAssertEqual(report.balance, 12345.922297)
        }
        await failing.verify([account])
        XCTAssertEqual(try db.history(account: account.id).count, 1)
    }

    func testFailedReadDoesNotEchoSecretsOrBecomeZero() async throws {
        _ = try seed()
        let failing = FixtureProvider(.unavailable("PRIVATE-token"))
        let report = try await run(using: failing)
        XCTAssertEqual(report.error, "unavailable")
        XCTAssertNil(report.balance)
        XCTAssertNil(report.availableCount)
        XCTAssertFalse(try (report.json() + report.text()).contains("PRIVATE"))
        _ = try await run(using: failing)
        await failing.verify([account])
        let recovered = try await run(["--refresh"])
        XCTAssertNil(recovered.error)
        XCTAssertEqual(recovered.exitCode, 0)
    }

    func testUnknownZeroAndExpiredInventoryAreDistinct() async throws {
        let db = try seed()
        var value = AccountSnapshot(configurationID: account.id, identity: "PRIVATE", source: "PRIVATE")
        try db.save(value)
        let unknown = try await run()
        XCTAssertNil(unknown.balance)
        XCTAssertNil(unknown.availableCount)
        XCTAssertEqual(unknown.details, "missing")
        value.benefitCount = 0
        value.benefitsChecked = true
        value.money = [.init(id: "codex.credits", title: "", amount: 0, currency: "Credits")]
        try db.save(value)
        let zero = try await run()
        XCTAssertEqual(zero.balance, 0)
        XCTAssertEqual(zero.availableCount, 0)
        value.benefitCount = 1
        value.benefits = [.init(id: "x", title: "", scope: "", expiresAt: old)]
        try db.save(value)
        let expired = try await run()
        XCTAssertNil(expired.availableCount)
        XCTAssertEqual(expired.details, "stale")
        XCTAssertTrue(expired.expirations.isEmpty)
    }

    func testAmbiguousAccountRequiresSelection() async throws {
        let db = try seed()
        let other = AccountConfiguration(provider: .codex, label: "Work")
        try db.write([other, account], key: "accounts")
        do { _ = try await run(); XCTFail("Expected ambiguous selection") }
        catch { XCTAssertEqual(error as? UsageCommand.Problem, .ambiguous) }
        _ = try await run(["--account", "Personal"])
        await provider.verify([account])
        XCTAssertTrue(try db.history(account: other.id).isEmpty)
    }
}
