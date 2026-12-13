import XCTest
@testable import JuicebarCore

final class DevinProviderTests: XCTestCase {
    private let account = AccountConfiguration(id: "fixture", provider: .devin)
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func varint(_ n: Int) -> Data {
        var value = n, result = Data()
        while value >= 128 { result.append(UInt8(value & 127) | 128); value >>= 7 }
        result.append(UInt8(value))
        return result
    }
    private func number(_ field: Int, _ value: Int) -> Data { varint(field << 3) + varint(value) }
    private func message(_ field: Int, _ data: Data) -> Data { varint(field << 3 | 2) + varint(data.count) + data }
    private func status(strategy: Int = 2, options: Data = Data(), values: Data? = nil, user: String = "fixture-user") -> Data {
        let details = message(2, Data("Pro".utf8)) + number(35, strategy) + options
        let daily = number(14, 25) + number(17, 1_800_050_000)
        let weekly = number(15, 80) + number(18, 1_800_500_000)
        let plan = message(1, details) + (values ?? daily + weekly)
        return message(7, Data("private-fixture".utf8)) + message(13, plan) + message(36, Data(user.utf8))
    }
    private func parse(_ data: Data) throws -> AccountSnapshot {
        let cache = DevinProvider.Cache(version: 1, fetched_at_secs: 1_800_000_000, identity_digest: "fixture", payload: data)
        return try ProviderParsing.devin(cache, configuration: account)
    }

    func testReadsOnlyQuotaFieldsAndKeepsProviderTimestamp() throws {
        let snapshot = try parse(status())
        XCTAssertEqual(snapshot.configurationID, account.id)
        XCTAssertEqual(snapshot.plan, "Pro")
        XCTAssertEqual(snapshot.observedAt, now)
        XCTAssertEqual(snapshot.windows.map(\.id), ["daily", "weekly"])
        XCTAssertEqual(snapshot.windows.map(\.kind), [.short, .weekly])
        XCTAssertEqual(snapshot.windows.map(\.scope), [.account, .account])
        XCTAssertEqual(snapshot.windows.map(\.usedPercent), [75, 20])
        XCTAssertEqual(snapshot.windows.map(\.duration), [86400, 604800])
        XCTAssertEqual(snapshot.windows.map(\.resetsAt), [now.addingTimeInterval(50000), now.addingTimeInterval(500000)])
        XCTAssertNotEqual(try parse(status(user: "another-user")).identity, snapshot.identity)
        let text = String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)
        XCTAssertFalse(text.contains("fixture-user"))
        XCTAssertFalse(text.contains("private-fixture"))
        XCTAssertFalse(account.provider.needsKey)
        XCTAssertTrue(ProviderRegistry().provider(for: .devin) is DevinProvider)
    }

    func testZeroRemainingRequiresResetAndVisibleQuotaPlan() throws {
        // Non-optional proto3 integers serialize zero by omitting the field.
        let exhausted = try parse(status(values: number(17, 1_800_050_000)))
        XCTAssertEqual(exhausted.windows.map(\.usedPercent), [100])
        XCTAssertEqual(exhausted.windows.map(\.id), ["daily"])
        XCTAssertEqual(try parse(status(options: number(36, 1))).windows.map(\.id), ["weekly"])
        XCTAssertEqual(try parse(status(options: number(37, 1))).windows.map(\.id), ["daily"])
        for data in [status(strategy: 1), status(strategy: 3), status(values: Data()), status(values: number(14, 20)),
                     status(options: number(36, 1) + number(37, 1))] {
            XCTAssertThrowsError(try parse(data)) {
                guard case ProviderFailure.unsupported = $0 else { return XCTFail("Expected unsupported plan") }
            }
        }
    }

    func testMalformedProtobufDoesNotInventValues() {
        let reset = number(17, 1_800_050_000)
        let malformed = [Data([0]), Data([0x6a, 0x7f]), Data(repeating: 0xff, count: 10), Data([0x0b]),
                         status().dropLast(), status(values: number(14, 101) + reset),
                         status(values: number(14, 1) + number(14, 2) + reset),
                         status(values: message(14, Data()) + reset),
                         status(values: number(17, Int.max))]
        for value in malformed {
            XCTAssertThrowsError(try parse(value)) {
                guard case ProviderFailure.invalidData = $0 else { return XCTFail("Expected invalid data") }
            }
        }
    }

    func testNewestLocalObservationWinsAndCannotBecomeFreshOnReread() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var config = account
        config.profileDirectory = directory.path
        let provider = ProviderRegistry().provider(for: .devin)
        func write(_ key: String, _ seconds: Int, _ payload: Data, version: Int = 1) throws {
            let digest = String(repeating: key, count: 64)
            let data = try JSONSerialization.data(withJSONObject: [
                "version": version, "identity_digest": digest, "fetched_at_secs": seconds, "payload": payload.base64EncodedString()
            ])
            try data.write(to: directory.appendingPathComponent("user_status.\(digest.prefix(16)).bin"))
        }
        try write("a", 1_700_000_000, status(), version: 2)
        XCTAssertThrowsError(try DevinProvider.read(configuration: config, directory: directory, now: now))
        try write("b", 1_700_002_000, status())
        try write("c", 1_700_000_000, status(user: "different"))
        try write("d", 2_500_000_000, status(user: "future"))
        let snapshot = try await provider.read(configuration: config, includeHistory: false)
        XCTAssertEqual(snapshot.observedAt, Date(timeIntervalSince1970: 1_700_002_000))
        XCTAssertFalse(snapshot.isFresh(at: now))
        XCTAssertTrue(WarningEngine.events(snapshot: snapshot, accountName: "fixture", history: [], settings: MonitorSettings(), sent: [], now: now).isEmpty)
        let again = try await provider.read(configuration: config, includeHistory: true)
        XCTAssertEqual(snapshot, again)
        try write("e", 1_700_004_000, status(strategy: 3))
        XCTAssertThrowsError(try DevinProvider.read(configuration: config, directory: directory, now: now))
        try write("f", 1_700_004_000, status(user: "ambiguous"))
        XCTAssertThrowsError(try DevinProvider.read(configuration: config, directory: directory, now: now)) {
            XCTAssertEqual($0 as? ProviderFailure, DevinProvider.invalid)
        }
    }

    func testLocalFileRejectsLinksAndExcessData() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("fixture")
        try Data([1, 2, 3]).write(to: file)
        let link = directory.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        XCTAssertThrowsError(try LocalProviderFile.read(link, limit: 3))
        XCTAssertThrowsError(try LocalProviderFile.read(file, limit: 2))
        XCTAssertThrowsError(try LocalProviderFile.read(directory, limit: 1024))
        XCTAssertEqual(try LocalProviderFile.read(file, limit: 3), Data([1, 2, 3]))
    }
}
