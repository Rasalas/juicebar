import Foundation

/// A passive source. Devin writes a new identity-tagged status cache as it refreshes
/// its own login. Reading the same file again must not renew the observation.
public struct DevinProvider: UsageProvider {
    public init() {}

    static var cacheDirectory: URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let root = ProcessInfo.processInfo.environment["XDG_CACHE_HOME"].flatMap {
            $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil
        } ?? home.appendingPathComponent(".cache")
        return root.appendingPathComponent("devin/cli")
    }

    private static func files(in directory: URL) -> [URL] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]
        let entries = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))) ?? []
        // Old logins and rotated cache names accumulate. Bound the work to recent files,
        // then use Devin's own fetch time (not filesystem order) to select the observation.
        return entries.compactMap { url -> (URL, Date)? in
            guard url.lastPathComponent.wholeMatch(of: #/user_status\.[a-f0-9]{16}\.bin/#) != nil,
                  let info = try? url.resourceValues(forKeys: keys), info.isRegularFile == true,
                  info.isSymbolicLink != true else { return nil }
            return (url, info.contentModificationDate ?? .distantPast)
        }.sorted { $0.1 > $1.1 }.prefix(16).map(\.0)
    }

    public static var hasLocalStatus: Bool { !files(in: cacheDirectory).isEmpty }

    public func read(configuration: AccountConfiguration, includeHistory: Bool) async throws -> AccountSnapshot {
        let directory = configuration.profileDirectory.isEmpty ? Self.cacheDirectory :
            URL(fileURLWithPath: NSString(string: configuration.profileDirectory).expandingTildeInPath)
        return try Self.read(configuration: configuration, directory: directory)
    }

    struct Cache: Decodable {
        let version: Int
        let fetched_at_secs: Int64
        let identity_digest: String
        let payload: Data
    }

    static var invalid: ProviderFailure { .invalidData(tr("Der lokale Devin-Status hat ein unbekanntes Format.")) }

    static func read(configuration: AccountConfiguration, directory: URL, now: Date = Date()) throws -> AccountSnapshot {
        let entries = files(in: directory)
        guard !entries.isEmpty else {
            throw ProviderFailure.unavailable(tr("Kein lokaler Devin-Status gefunden. Öffne die angemeldete Devin-CLI und prüfe dort /usage."))
        }
        var latest: Cache?
        var ambiguous = false
        for url in entries {
            try Task.checkCancellation()
            guard let data = try? LocalProviderFile.read(url, limit: 2 * 1024 * 1024),
                  let cache = try? JSONDecoder().decode(Cache.self, from: data),
                  cache.identity_digest.utf8.count == 64,
                  url.lastPathComponent == "user_status.\(cache.identity_digest.prefix(16)).bin",
                  cache.fetched_at_secs > 0, Double(cache.fetched_at_secs) <= now.timeIntervalSince1970 + 60 else { continue }
            if let current = latest, cache.fetched_at_secs <= current.fetched_at_secs {
                if cache.fetched_at_secs == current.fetched_at_secs { ambiguous = true }
                continue
            }
            latest = cache
            ambiguous = false
        }
        guard let latest, latest.version == 1, !ambiguous else { throw invalid }
        return try ProviderParsing.devin(latest, configuration: configuration)
    }
}

extension ProviderParsing {
    static func devin(_ cache: DevinProvider.Cache, configuration: AccountConfiguration) throws -> AccountSnapshot {
        let unsupported = ProviderFailure.unsupported(tr("Devin meldet für dieses Konto keine Tages- oder Wochenlimits."))
        // UserStatus → PlanStatus → PlanInfo. Ignore all unrelated fields, including personal data.
        let user = try DevinFields(cache.payload, messages: [5, 13, 36])
        guard let status = user.messages[13] else { throw unsupported }
        let plan = try DevinFields(status, messages: [1], numbers: [14, 15, 17, 18])
        guard let info = plan.messages[1] else { throw unsupported }
        let details = try DevinFields(info, messages: [2], numbers: [35, 36, 37])
        guard details.numbers[35] == 2 else { throw unsupported } // BILLING_STRATEGY_QUOTA
        let observedAt = Date(timeIntervalSince1970: Double(cache.fetched_at_secs))
        var windows: [QuotaWindow] = []
        func add(id: String, title: String, kind: QuotaLimitKind, duration: Double, hidden: Int, percent: Int, reset: Int) throws {
            guard details.numbers[hidden, default: 0] == 0 else { return }
            // In proto3 a zero remaining percentage is omitted. Only infer it when
            // this quota has an explicit reset and the plan exposes this window.
            guard let seconds = plan.numbers[reset], seconds > 0 else { return }
            let remaining = plan.numbers[percent, default: 0]
            guard remaining <= 100, let date = QuotaNumbers.date(Date(timeIntervalSince1970: Double(seconds))) else {
                throw DevinProvider.invalid
            }
            windows.append(QuotaWindow(id: id, title: title, usedPercent: 100 - Double(remaining),
                                       resetsAt: date, duration: duration, kind: kind, scope: .account))
        }
        try add(id: "daily", title: tr("Tag"), kind: .short, duration: 86400, hidden: 36, percent: 14, reset: 17)
        try add(id: "weekly", title: tr("Woche"), kind: .weekly, duration: 604800, hidden: 37, percent: 15, reset: 18)
        guard !windows.isEmpty else { throw unsupported }
        // Cache filenames can rotate for the same login. Persist only a digest of its user/team pair.
        let identity = user.string(36).map { stableID("devin|\($0)|\(user.string(5) ?? "")") }
            ?? stableID("devin|\(cache.identity_digest)")
        return AccountSnapshot(configurationID: configuration.id, identity: identity, plan: details.string(2) ?? "",
                               observedAt: observedAt, source: tr("Devin · lokaler CLI-Status"), windows: windows)
    }
}

/// Read only the selected varints and length-delimited fields of one protobuf message.
/// No recursive traversal of unknown data. Reject invalid tags, overflow and truncation.
private struct DevinFields {
    var numbers: [Int: UInt64] = [:]
    var messages: [Int: Data] = [:]

    func string(_ number: Int) -> String? {
        guard let bytes = messages[number], !bytes.isEmpty, bytes.count <= 256 else { return nil }
        return String(data: bytes, encoding: .utf8)
    }

    init(_ data: Data, messages wantedMessages: Set<Int>, numbers wantedNumbers: Set<Int> = []) throws {
        var index = data.startIndex
        func varint() throws -> UInt64 {
            var value: UInt64 = 0
            for shift in stride(from: 0, through: 63, by: 7) {
                guard index < data.endIndex else { throw DevinProvider.invalid }
                let byte = data[index]
                index += 1
                guard shift < 63 || byte <= 1 else { throw DevinProvider.invalid }
                value |= UInt64(byte & 127) << shift
                if byte < 128 { return value }
            }
            throw DevinProvider.invalid
        }
        while index < data.endIndex {
            let tag = try varint()
            guard tag >= 8, tag <= UInt32.max else { throw DevinProvider.invalid }
            let field = Int(tag >> 3), wire = tag & 7
            if wantedNumbers.contains(field) {
                guard wire == 0, numbers[field] == nil else { throw DevinProvider.invalid }
                numbers[field] = try varint()
                continue
            }
            if wantedMessages.contains(field), wire != 2 { throw DevinProvider.invalid }
            let length: UInt64
            switch wire {
            case 0: _ = try varint(); continue
            case 1: length = 8
            case 2: length = try varint()
            case 5: length = 4
            default: throw DevinProvider.invalid
            }
            guard length <= data.endIndex - index else { throw DevinProvider.invalid }
            let end = index + Int(length)
            if wantedMessages.contains(field) {
                guard messages[field] == nil else { throw DevinProvider.invalid }
                messages[field] = data[index..<end]
            }
            index = end
        }
    }
}
