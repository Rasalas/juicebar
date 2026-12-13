import XCTest
@testable import JuicebarCore

final class AntigravityProviderTests: XCTestCase {
    private let account = AccountConfiguration(id: "fixture", provider: .antigravity)
    private let response = """
    {
      "status":"SUCCESS","command":{"name":"usage","data":{"groups":[
        {"name":"Gemini Models","buckets":[
          {"id":"gemini-weekly","window":"weekly","remaining_fraction":0.65,"reset_time":"2027-01-08T03:00:00Z"},
          {"id":"gemini-5h","window":"5h","remaining_fraction":0,"reset_time":"2027-01-01T04:30:00.500Z"}
        ]},
        {"name":"Claude and GPT models","buckets":[
          {"id":"3p-5h","window":"5h","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"},
          {"id":"3p-weekly","window":"weekly","remaining_fraction":0.9},
          {"id":"count","remaining_count":10}
        ]}
      ]}}, "unrelated":"private-fixture"
    }
    """

    func testIndependentModelGroupsAndUnusedLimits() throws {
        let snapshot = try ProviderParsing.antigravity(Data(response.utf8), configuration: account)
        XCTAssertEqual(snapshot.configurationID, account.id)
        XCTAssertEqual(snapshot.windows.map(\.id), ["3p-5h", "3p-weekly", "gemini-5h", "gemini-weekly"])
        XCTAssertEqual(snapshot.windows.map(\.usedPercent), [0, 10, 100, 35])
        XCTAssertEqual(snapshot.windows.map(\.kind), [.short, .weekly, .short, .weekly])
        XCTAssertEqual(snapshot.windows.map(\.duration), [18000, 604800, 18000, 604800])
        XCTAssertTrue(snapshot.windows.allSatisfy { $0.scope == .model && !WeeklyReach.isShort($0) })
        XCTAssertTrue(snapshot.windows[0].title.contains("Claude/GPT"))
        XCTAssertTrue(snapshot.windows[3].title.contains("Gemini"))
        XCTAssertEqual(snapshot.windows.map { $0.resetsAt != nil }, [false, false, true, true])
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self).contains("private-fixture"))
        XCTAssertFalse(account.provider.needsKey)
        XCTAssertTrue(ProviderRegistry().provider(for: .antigravity) is AntigravityProvider)
    }

    func testRejectsMalformedEnvelopesValuesAndDuplicateIDs() throws {
        for (old, new) in [("SUCCESS", "FAILURE"), ("usage", "models"), ("groups", "rows"), ("buckets", "limits"),
                           ("0.65", "-1"), ("0.65", "1.1"), ("0.65", "false"), ("0.65", "null"),
                           ("gemini-weekly", "gemini-5h"), ("remaining_fraction", "unknown")] {
            let data = Data(response.replacingOccurrences(of: old, with: new).utf8)
            XCTAssertThrowsError(try ProviderParsing.antigravity(data, configuration: account), new)
        }
        let future = response.replacingOccurrences(of: #""window":"5h""#, with: #""window":"future","name":"Special""#)
        let snapshot = try ProviderParsing.antigravity(Data(future.utf8), configuration: account)
        let unknown = snapshot.windows[0]
        XCTAssertEqual(unknown.kind, .unknown)
        XCTAssertNil(unknown.duration)
        XCTAssertFalse(unknown.supportsPace)
        XCTAssertTrue(unknown.title.contains("Special"))
    }

    private func fixture(_ script: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("fake agy")
        try Data(("#!/bin/sh\n" + script).utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }

    func testUsesCompatibleFallbackAndNeverSendsAPrompt() throws {
        let old = try fixture(#"[ "$*" = "--version" ] && echo 1.4.9 || touch "$0.unexpected""#)
        let current = try fixture("""
        [ "$AGY_CLI_DISABLE_AUTO_UPDATE" = true ] || exit 1
        [ -z "$GEMINI_API_KEY$GOOGLE_API_KEY$GEMINI_HOME" ] || exit 2
        if [ "$*" = "--version" ]; then printf '1.5.22'; exit; fi
        [ "$#" = 2 ] && [ "$1" = usage ] && [ "$2" = --json ] || exit 3
        if read input; then exit 4; fi
        printf 'harmless diagnostic' >&2
        printf '%s' '\(response)'
        """)
        let result = try AntigravityProvider.read(configuration: account, candidates: [old, current])
        XCTAssertEqual(result.windows.count, 4)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path + ".unexpected"))
        XCTAssertEqual(AntigravityProvider.candidates(custom: old.path), [old])
        XCTAssertTrue(AntigravityProvider.candidates(custom: old.path + ".missing").isEmpty)
        XCTAssertThrowsError(try AntigravityProvider.read(configuration: account, candidates: [old])) {
            guard case ProviderFailure.needsSetup = $0 else { return XCTFail("Expected update guidance") }
        }
        for version in ["1.5.21", "1.2", "1.5.22-preview", "unknown", "0.99.99"] {
            XCTAssertFalse(AntigravityProvider.supportsUsage(version))
        }
        XCTAssertTrue(AntigravityProvider.supportsUsage("1.5.30\n"))
        XCTAssertTrue(AntigravityProvider.supportsUsage("1.10.0"))
    }

    func testFailureRejectsEvenValidOutputWithoutRetryingOrLeakingDiagnostics() throws {
        let failed = try fixture("""
        if [ "$*" = "--version" ]; then echo 1.5.23; exit; fi
        printf '%s' '\(response)'
        echo 'private-fixture rate limit' >&2
        exit 1
        """)
        let fallback = try fixture(#"touch "$0.unexpected""#)
        XCTAssertThrowsError(try AntigravityProvider.read(configuration: account, candidates: [failed, fallback])) {
            XCTAssertEqual($0 as? ProviderFailure, .rateLimited(900))
            XCTAssertFalse($0.localizedDescription.contains("private-fixture"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: fallback.path + ".unexpected"))
    }

    func testActiveT3ManifestRequiresCompletedMatchingRelease() throws {
        let executable = try fixture("exit 0")
        let root = executable.deletingLastPathComponent()
        let id = String(repeating: "a", count: 64)
        let directory = root.appendingPathComponent("versions/\(id)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let active = root.appendingPathComponent("active.json")
        try Data(#"{"releaseId":"\#(id)"}"#.utf8).write(to: active)
        let binary = directory.appendingPathComponent("antigravity")
        try FileManager.default.copyItem(at: executable, to: binary)
        XCTAssertNil(AntigravityProvider.managedExecutable(in: root))
        let bytes = try Data(contentsOf: binary).count
        let record = directory.appendingPathComponent(".install-complete.json")
        try Data(#"{"releaseId":"\#(id)","executable":{"name":"antigravity","bytes":\#(bytes)}}"#.utf8).write(to: record)
        XCTAssertEqual(AntigravityProvider.managedExecutable(in: root), binary)
        try Data("invalid size".utf8).write(to: binary)
        XCTAssertNil(AntigravityProvider.managedExecutable(in: root))
        try Data(#"{"releaseId":"../../other"}"#.utf8).write(to: active)
        XCTAssertNil(AntigravityProvider.managedExecutable(in: root))
    }

    func testOneShotProcessBoundsStreamsAndWaitsForExit() throws {
        for script in ["printf 12345", "head -c 17000 /dev/zero >&2", "exec 1>&- 2>&-; sleep 5"] {
            let executable = try fixture(script)
            XCTAssertThrowsError(try ProcessClient.run(executable: executable, arguments: [], environment: [:], timeout: 0.3, maximumResponseBytes: 4)) {
                if script.contains("sleep") { XCTAssertEqual($0 as? ProviderFailure, .timedOut) }
                else if case ProviderFailure.invalidData = $0 {} else { XCTFail("Expected response cap") }
            }
        }
    }

    func testBackgroundChecksUseFiveMinuteMinimum() {
        var policy = AccountRefreshPolicy()
        let now = Date()
        policy.succeeded(account: account, refreshSeconds: 60, includedHistory: false, now: now)
        XCTAssertFalse(policy.isDue(id: account.id, force: false, now: now.addingTimeInterval(299)))
        XCTAssertTrue(policy.isDue(id: account.id, force: false, now: now.addingTimeInterval(300)))
        policy.failed(id: account.id, error: ProviderFailure.network, refreshSeconds: 60, now: now, provider: account.provider)
        XCTAssertFalse(policy.isDue(id: account.id, force: false, now: now.addingTimeInterval(299)))
    }

    func testCancellingAQuotaRequestStopsTheChild() async throws {
        let executable = try fixture("""
        if [ "$*" = "--version" ]; then echo 1.5.22; exit; fi
        touch "$0.started"
        sleep 10
        """)
        var config = account
        config.executablePath = executable.path
        let task = Task { try await AntigravityProvider().read(configuration: config, includeHistory: false) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !FileManager.default.fileExists(atPath: executable.path + ".started"), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: executable.path + ".started"))
        let start = ContinuousClock.now
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Cancelled quota read succeeded")
        } catch is CancellationError {}
        XCTAssertLessThan(start.duration(to: .now), .seconds(2))
    }
}
