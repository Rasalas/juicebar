import XCTest
@testable import JuicebarCore

final class ActivityTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func record(_ text: String) throws -> [String: Any] { try JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String: Any] }
    func testModernCodexDoesNotDoubleCountLegacyCacheOrReasoning() throws {
        var parser = UsageLogParser(source: .codex, fileID: "file")
        parser.consume(try record(#"{"timestamp":"2026-09-25T12:00:00Z","type":"token_usage_record","payload":{"response_id":"response-a","usage":{"input_tokens":100,"cached_input_tokens":60,"output_tokens":20,"reasoning_output_tokens":10}}}"#))
        parser.consume(try record(#"{"timestamp":"2026-09-25T12:00:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":120},"last_token_usage":{"input_tokens":100,"output_tokens":20}}}}"#))
        XCTAssertEqual(parser.events.count, 1)
        XCTAssertEqual(parser.events.first?.tokens, 120)
        XCTAssertNotEqual(parser.events.first?.id, "response-a")
    }
    func testLegacyCodexUsesCumulativeDeltasAndKeepsIdenticalRealRequests() throws {
        var parser = UsageLogParser(source: .codex, fileID: "file")
        for (index, total) in [120, 120, 240, 360].enumerated() {
            parser.consume(["timestamp": now.addingTimeInterval(Double(index)).timeIntervalSince1970, "type": "event_msg", "payload": ["type": "token_count", "info": ["total_token_usage": ["total_tokens": total], "last_token_usage": ["input_tokens": 100, "output_tokens": 20]]]])
        }
        XCTAssertEqual(parser.events.count, 3)
        XCTAssertEqual(parser.events.reduce(0) { $0 + $1.tokens }, 360)
    }
    func testClaudeBlocksAndCopiedResponsesDeduplicate() throws {
        var parser = UsageLogParser(source: .claude, fileID: "file")
        for output in [10, 20, 20] {
            parser.consume(["type": "assistant", "timestamp": now.timeIntervalSince1970, "requestId": "request", "message": ["id": "message", "model": "claude", "usage": ["input_tokens": 2, "cache_read_input_tokens": 100, "cache_creation_input_tokens": 40, "output_tokens": output, "output_tokens_details": ["thinking_tokens": 10]]]])
        }
        let report = ActivityReport(events: parser.events + parser.events, now: now)
        XCTAssertEqual(report.days.first?.responses, 1)
        XCTAssertEqual(report.days.first?.tokens, 162)
    }
    func testForkBurstDoesNotCountParentUsage() {
        var parser = UsageLogParser(source: .codex, fileID: "fork")
        parser.consume(["type": "session_meta", "timestamp": now.timeIntervalSince1970, "payload": ["id": "child", "forked_from_id": "parent"]])
        for (offset, total) in [(0.1, 1000), (0.2, 2000), (8.0, 2100)] {
            parser.consume(["type": "event_msg", "timestamp": now.addingTimeInterval(offset).timeIntervalSince1970, "payload": ["type": "token_count", "info": ["total_token_usage": ["total_tokens": total], "last_token_usage": ["input_tokens": 90, "output_tokens": 10]]]])
        }
        XCTAssertEqual(parser.events.count, 1)
        XCTAssertEqual(parser.events.first?.tokens, 100)
    }
    func testCalendarUsesLocalDaysAndKeepsSourcesSeparate() {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 7200)!
        let date = ISO8601DateFormatter().date(from: "2026-09-25T23:00:00Z")!
        let events = ActivitySource.allCases.map { ActivityEvent(id: "same-id", source: $0, date: date, model: "m", tokens: 100) }
        let report = ActivityReport(events: events, now: date, calendar: calendar)
        XCTAssertEqual(report.days.count, ActivitySource.allCases.count)
        XCTAssertEqual(report.days.map(\.tokens).reduce(0, +), Double(ActivitySource.allCases.count) * 100)
        XCTAssertEqual(calendar.component(.day, from: report.days[0].day), 26)
    }
    func testDayAggregationMatchesCalendarAcrossMidnightAndDST() throws {
        let formatter = ISO8601DateFormatter()
        for (zone, start) in [("Europe/Berlin", "2026-03-28T00:00:00Z"), ("Europe/Berlin", "2026-10-24T00:00:00Z"),
                              ("Australia/Lord_Howe", "2026-10-03T00:00:00Z"), ("Pacific/Apia", "2011-12-29T00:00:00Z")] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
            let first = try XCTUnwrap(formatter.date(from: start))
            let events = (0..<288).map { index in ActivityEvent(id: "\(index)", source: .gemini, date: first.addingTimeInterval(Double(index) * 900), model: "fixture", tokens: 1) }
            let expected = Dictionary(grouping: events, by: { calendar.startOfDay(for: $0.date) }).mapValues(\.count)
            let report = ActivityReport(events: Array(events.reversed()), now: first.addingTimeInterval(4 * 86400), calendar: calendar)
            XCTAssertEqual(Dictionary(uniqueKeysWithValues: report.days.map { ($0.day, $0.responses) }), expected, zone)
        }
    }

    func testCacheInvalidatesChangedFilesWithoutCopyingContent() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let logs = root.appendingPathComponent("logs"), cache = root.appendingPathComponent("cache")
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = logs.appendingPathComponent("test.jsonl")
        func line(_ id: String) throws -> Data {
            var data = try JSONSerialization.data(withJSONObject: ["type": "assistant", "timestamp": Date().timeIntervalSince1970, "message": ["id": id, "content": "PRIVATE_TRANSCRIPT_SENTINEL", "model": "m", "usage": ["input_tokens": 10, "output_tokens": 5]]])
            data.append(10); return data
        }
        let first = try line("a"); try first.write(to: file)
        let roots = [ActivityLogs.Root(source: .claude, url: logs)]
        XCTAssertEqual(try ActivityLogs.read(roots: roots, cacheDirectory: cache).events.count, 1)
        let cacheFile = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil).first)
        let cached = try Data(contentsOf: cacheFile)
        XCTAssertNil(cached.range(of: Data("PRIVATE_TRANSCRIPT_SENTINEL".utf8)))
        XCTAssertEqual(try ActivityLogs.read(roots: roots, cacheDirectory: cache).events.count, 1)
        XCTAssertEqual(try Data(contentsOf: cacheFile), cached)
        let updated = try first + line("b")
        try updated.write(to: file)
        XCTAssertEqual(try ActivityLogs.read(roots: roots, cacheDirectory: cache).events.count, 2)
        XCTAssertEqual(try Data(contentsOf: file), updated)
    }
    func testLargeTranscriptDoesNotHideUsageOrCreateFalseWarnings() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let content = String(repeating: "x", count: 5 * 1024 * 1024)
        var data = try JSONSerialization.data(withJSONObject: ["type": "user", "message": ["content": content]])
        data.append(10)
        data.append(try JSONSerialization.data(withJSONObject: ["type": "assistant", "timestamp": Date().timeIntervalSince1970, "message": ["id": "large-response", "model": "claude-opus-5", "content": content, "usage": ["input_tokens": 10, "output_tokens": 5]]]))
        data.append(10)
        try data.write(to: root.appendingPathComponent("large.jsonl"))
        let result = try ActivityLogs.read(roots: [.init(source: .claude, url: root)], cacheDirectory: nil)
        XCTAssertEqual(result.events.count, 1, "An oversized transcript must not discard its usage")
        XCTAssertTrue(result.notices.isEmpty, "Valid chat content is not damaged usage")
    }

    func testSSHRejectsShellSyntaxAndOptions() {
        for host in ["workstation", "user@host.example", "my-server_2"] { XCTAssertTrue(SSHActivity.isValidHost(host)) }
        for host in ["", "-oProxyCommand=bad", "workstation;echo x", "$(id)", "workstation\nother", "workstation host"] { XCTAssertFalse(SSHActivity.isValidHost(host)) }
    }
    func testOldSettingsKeepWarningsAndDefaultToRemainingAndAllAccounts() throws {
        var settings = MonitorSettings(); settings.threshold = 73; settings.soundEnabled = false
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as! [String: Any]
        json.removeValue(forKey: "quotaDisplay"); json.removeValue(forKey: "trayStyle")
        let decoded = try JSONDecoder().decode(MonitorSettings.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(decoded.threshold, 73); XCTAssertFalse(decoded.soundEnabled)
        XCTAssertEqual(decoded.displayMode, .remaining); XCTAssertEqual(decoded.menuStyle, .lines)
        XCTAssertEqual(decoded.displayMode.value(used: 20), 80)
    }
    func testMenuShowsEveryLimitInStableAccountOrder() {
        let accounts = [AccountConfiguration(id: "a", provider: .codex), AccountConfiguration(id: "b", provider: .claude)]
        let snapshots = ["a": AccountSnapshot(configurationID: "a", identity: "a", observedAt: now, source: "test", windows: [QuotaWindow(id: "w", title: "Woche", usedPercent: 20, duration: 604800)]),
                         "b": AccountSnapshot(configurationID: "b", identity: "b", observedAt: now, source: "test", windows: [QuotaWindow(id: "five_hour", title: "5 Stunden", usedPercent: 27, duration: 18000), QuotaWindow(id: "seven_day", title: "Woche", usedPercent: 36, duration: 604800)])]
        var settings = MonitorSettings()
        let meters = TraySelection.meters(accounts: accounts, snapshots: snapshots, failures: [], settings: settings, now: now)
        XCTAssertEqual(meters.map(\.account.id), ["a", "b", "b"])
        XCTAssertEqual(meters.map(\.windowLabel), ["W", "5h", "W"])
        XCTAssertEqual(meters.map { $0.window?.usedPercent }, [20, 27, 36])
        settings.trayStyle = .focused; settings.selectedTrayAccount = "b"
        XCTAssertEqual(TraySelection.meters(accounts: accounts, snapshots: snapshots, failures: [], settings: settings, now: now).first?.window?.id, "seven_day")
        settings.selectedTrayWindow = "five_hour"
        XCTAssertEqual(TraySelection.meters(accounts: accounts, snapshots: snapshots, failures: ["b"], settings: settings, now: now).first?.fresh, false)
        settings.selectedTrayWindow = "removed"
        XCTAssertNil(TraySelection.meters(accounts: accounts, snapshots: snapshots, failures: [], settings: settings, now: now).first?.window)
    }
    func testLegacyTrayStylesMigrateWithoutChangingWarningPreferences() throws {
        for legacy in ["all", "glasses"] {
            var original = MonitorSettings(); original.threshold = 72; original.soundEnabled = false
            var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as! [String: Any]
            json["trayStyle"] = legacy
            let decoded = try JSONDecoder().decode(MonitorSettings.self, from: JSONSerialization.data(withJSONObject: json))
            XCTAssertEqual(decoded.menuStyle, .lines)
            XCTAssertEqual(decoded.threshold, 72)
            XCTAssertFalse(decoded.soundEnabled)
        }
    }
    func testLineSlotsKeepModelLimitsAndExpiredWindowsWithoutReorderingByUsage() {
        let codex = AccountConfiguration(id: "cx", provider: .codex)
        let claude = AccountConfiguration(id: "cl", provider: .claude)
        let go = AccountConfiguration(id: "go", provider: .opencodeGo)
        let disabled = AccountConfiguration(id: "off", provider: .codex, enabled: false)
        let windows = [QuotaWindow(id: "iguana_necktie", title: "Iguana Necktie", usedPercent: 0),
                       QuotaWindow(id: "nimbus_quill", title: "Nimbus Quill", usedPercent: 0),
                       QuotaWindow(id: "model.fable", title: "Fable · Woche", usedPercent: 95, duration: 604800),
                       QuotaWindow(id: "seven_day", title: "Woche", usedPercent: 12, resetsAt: now.addingTimeInterval(-1), duration: 604800),
                       QuotaWindow(id: "five_hour", title: "5 Stunden", usedPercent: 65, duration: 18000)]
        let snapshot = AccountSnapshot(configurationID: "cl", identity: "cl", observedAt: now, source: "test", windows: windows)
        let meters = TraySelection.meters(accounts: [go, claude, disabled, codex], snapshots: ["cl": snapshot], failures: ["cl"], settings: MonitorSettings(), now: now)
        XCTAssertEqual(meters.map(\.account.id), ["cx", "cl", "cl", "cl", "go"])
        XCTAssertEqual(meters.compactMap { $0.window?.id }, ["five_hour", "seven_day", "model.fable"])
        XCTAssertTrue(meters[2].expired)
        XCTAssertFalse(meters[1].fresh)
        XCTAssertNil(meters.last?.window)
        XCTAssertEqual(Set(meters.map(\.id)).count, meters.count)
    }

    func testTrayVisibilityPersistsPerAccountAndOnlyChangesFutureDefaults() throws {
        let a = AccountConfiguration(id: "a", provider: .claude)
        let b = AccountConfiguration(id: "b", provider: .claude)
        let windows = [QuotaWindow(id: "five_hour", title: "5 Stunden", usedPercent: 22),
                       QuotaWindow(id: "nimbus_quill", title: "Nimbus Quill", usedPercent: 0)]
        let snapshot = AccountSnapshot(configurationID: "a", identity: "a", observedAt: now, source: "test", windows: windows)
        var settings = MonitorSettings()
        settings.setNewTrayLimitsVisible(false, accounts: [a], snapshots: ["a": snapshot])
        XCTAssertTrue(settings.showsTrayLimit(account: a, windowID: "five_hour"))
        XCTAssertFalse(settings.showsTrayLimit(account: a, windowID: "SUPERHYPERMEGA"))
        settings.setTrayLimit(accountID: a.id, windowID: "nimbus_quill", visible: true)
        settings = try JSONDecoder().decode(MonitorSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertTrue(settings.showsTrayLimit(account: a, windowID: "nimbus_quill"))
        XCTAssertFalse(settings.showsTrayLimit(account: b, windowID: "nimbus_quill"))
        settings.setTrayLimit(accountID: a.id, windowID: "five_hour", visible: false)
        settings.setTrayLimit(accountID: a.id, windowID: "nimbus_quill", visible: false)
        XCTAssertTrue(TraySelection.meters(accounts: [a], snapshots: ["a": snapshot], failures: [], settings: settings, now: now).isEmpty)
        XCTAssertEqual(snapshot.windows.count, 2)
        settings.trayStyle = .focused; settings.selectedTrayAccount = a.id; settings.selectedTrayWindow = "nimbus_quill"
        XCTAssertNil(TraySelection.meters(accounts: [a], snapshots: ["a": snapshot], failures: [], settings: settings, now: now).first?.window)
    }

    func testWeeklyTrayModeSurvivesNewLimitsAndRestoresCustomChoices() throws {
        let account = AccountConfiguration(id: "work", provider: .claude)
        let personal = AccountConfiguration(id: "personal", provider: .claude)
        var snapshot = AccountSnapshot(configurationID: account.id, identity: "work", observedAt: now, source: "test",
                                       windows: [QuotaWindow(id: "five_hour", title: "5 Stunden", usedPercent: 70),
                                                 QuotaWindow(id: "seven_day", title: "Woche", usedPercent: 20)])
        var settings = MonitorSettings()
        func lines() -> [String] {
            TraySelection.meters(accounts: [account], snapshots: [account.id: snapshot], failures: [],
                                 settings: settings, now: now).compactMap { $0.window?.id }
        }
        settings.setTrayLimit(accountID: account.id, windowID: "seven_day", visible: false)
        settings.setTrayLimitMode(.weekly, for: account.id)
        settings = try JSONDecoder().decode(MonitorSettings.self, from: JSONEncoder().encode(settings))
        snapshot.windows.append(QuotaWindow(id: "model.Fable", title: "Fable", usedPercent: 30))
        XCTAssertEqual(lines(), ["seven_day"])
        XCTAssertEqual(settings.trayLimitMode(for: personal.id), .individual)
        XCTAssertEqual(QuotaOrder.visibleWindows(snapshot.windows, provider: .claude).count, 3)
        snapshot.windows.removeAll { $0.id == "seven_day" }
        XCTAssertEqual(lines(), [])
        settings.setTrayLimitMode(.hidden, for: account.id)
        XCTAssertTrue(TraySelection.meters(accounts: [account], snapshots: [:], failures: [], settings: settings, now: now).isEmpty)
        settings.trayStyle = .focused
        XCTAssertEqual(lines(), ["five_hour"])
        settings.trayStyle = .lines
        settings.setTrayLimitMode(.individual, for: account.id)
        snapshot.windows.append(QuotaWindow(id: "seven_day", title: "Woche", usedPercent: 20))
        XCTAssertEqual(lines(), ["five_hour", "model.Fable"])
    }

    func testWeeklyTrayModeSupportsOpenCodeAndModelOnlyQuotas() {
        let go = AccountConfiguration(id: "go", provider: .opencodeGo)
        let agy = AccountConfiguration(id: "agy", provider: .antigravity)
        let snapshots = [
            "go": AccountSnapshot(configurationID: "go", identity: "go", source: "test", windows:
                ["weekly", "monthly", "rolling"].map { QuotaWindow(id: $0, title: $0, usedPercent: 10) }),
            "agy": AccountSnapshot(configurationID: "agy", identity: "agy", source: "test", windows: [
                QuotaWindow(id: "a", title: "A", usedPercent: 10, kind: .weekly, scope: .model),
                QuotaWindow(id: "b", title: "B", usedPercent: 10, kind: .short, scope: .model),
                QuotaWindow(id: "c", title: "C", usedPercent: 10, kind: .weekly, scope: .model)])
        ]
        var settings = MonitorSettings()
        settings.setTrayLimitMode(.weekly, for: go.id)
        settings.setTrayLimitMode(.weekly, for: agy.id)
        let meters = TraySelection.meters(accounts: [go, agy], snapshots: snapshots, failures: [], settings: settings, now: now)
        XCTAssertEqual(meters.compactMap { $0.window?.id }, ["a", "c", "weekly"])
    }

}
