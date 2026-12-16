import AppKit
import JuicebarCore

struct UsageCommand {
    static let help = """
    Usage: juicebars usage [--provider codex] [--account NAME] [--source oauth]
                          [--format text|json] [--offline | --refresh]
           juicebars --help

    Show Codex credits, limits and free resets from Juicebars.
    While the app runs, only read its cache. Otherwise fetch once if missing
    or stale (older than 17 minutes). Never spend a reset or launch the app.
      --account NAME   Select an enabled Codex account by its Juicebars label or ID.
      --source oauth   Use the existing Codex login (default). No token required.
      --offline        Only read local data, even if stale or missing.
      --refresh        Update via the running app or directly when it is closed.
                       Provider cooldowns apply. Incompatible with --offline.
      --format json    Print a single JSON object with UTC timestamps.
      -h, --help       Show help.
    """

    enum Mode { case automatic, offline, refresh }
    var mode: Mode = .automatic
    var json = false
    var account: String?

    enum Problem: String, Error {
        case arguments = "Invalid arguments. See juicebars --help."
        case conflicting = "--offline and --refresh cannot be used together."
        case noAccount = "No matching enabled Codex account. Check Juicebars settings."
        case ambiguous = "Several Codex accounts match. Use --account with a unique label or ID."
        case storage = "Cannot read or save the Juicebars cache."
    }

    init(_ arguments: [String]) throws {
        var args = arguments.makeIterator()
        guard args.next() == "usage" else { throw Problem.arguments }
        var seen = Set<String>()
        while let option = args.next() {
            guard seen.insert(option).inserted else { throw Problem.arguments }
            switch option {
            case "--refresh", "--offline":
                guard mode == .automatic else { throw Problem.conflicting }
                mode = option == "--offline" ? .offline : .refresh
            case "--provider": guard args.next() == "codex" else { throw Problem.arguments }
            case "--source": guard args.next() == "oauth" else { throw Problem.arguments }
            case "--format":
                guard let format = args.next(), ["text", "json"].contains(format) else { throw Problem.arguments }
                json = format == "json"
            case "--account":
                guard let value = args.next(), !value.isEmpty, !value.hasPrefix("-") else { throw Problem.arguments }
                account = value
            default: throw Problem.arguments
            }
        }
    }

    func select(from database: HistoryDatabase?) throws -> AccountConfiguration {
        let saved = try database?.read([AccountConfiguration].self, key: "accounts")
        // The app does not persist auto-detected accounts until the first edit.
        let accounts = saved ?? [AccountConfiguration(id: "default-codex", provider: .codex)]
        let selected = accounts.filter { item in
            item.provider == .codex && item.enabled && (account == nil || account == item.id || account == item.displayName)
        }
        guard let first = selected.first else { throw Problem.noAccount }
        guard selected.count == 1 else { throw Problem.ambiguous }
        return first
    }

    static func runningApp() -> Int32? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "app.juicebar.desktop")
            .first { !$0.isTerminated && $0.processIdentifier != getpid() }?.processIdentifier
    }

    func run(directory: URL = HistoryDatabase.defaultDirectory,
             provider: any UsageProvider = CodexProvider(),
             runningApp: () -> Int32? = Self.runningApp,
             request: (Int32, String) async -> UsageRefreshRequest.Result = UsageRefreshRequest.send) async throws -> UsageReport {
        let path = HistoryDatabase.file(in: directory).path
        func reader() throws -> HistoryDatabase? {
            guard FileManager.default.fileExists(atPath: path) else { return nil }
            return try HistoryDatabase(path: path, readOnly: true)
        }
        let db = try reader()
        let selected = try select(from: db)
        let id = selected.id
        let cache = try CodexUsageCache(database: db, id: id)
        let force = mode == .refresh
        guard mode != .offline, force || cache.snapshot?.isFresh(at: Date()) != true else { return UsageReport(cache) }

        do {
            if let pid = runningApp() {
                guard force else { return UsageReport(cache) }
                let key = UsageRefreshRequest.key(id: id, observedAt: cache.snapshot?.observedAt)
                let result = await request(pid, key)
                let updated = try CodexUsageCache(database: reader(), id: id)
                if updated.changed(since: cache) || (result == .cooldown && updated.failure != nil) {
                    return UsageReport(updated)
                }
                return UsageReport(updated, error: result == .updated ? "storage" : result.rawValue)
            }

            let lock = try await CodexReadLock.acquire(directory: directory, id: id)
            defer { withExtendedLifetime(lock) {} }
            let writer = try HistoryDatabase(path: path)
            guard try select(from: writer) == selected else { throw Problem.noAccount }
            let latest = try CodexUsageCache(database: writer, id: id)
            if latest.changed(since: cache) || latest.failure?.blocks(force: force, now: Date()) == true {
                return UsageReport(latest)
            }
            let snapshot: AccountSnapshot
            do {
                snapshot = try await provider.read(configuration: selected, includeHistory: false)
            } catch {
                guard try select(from: writer) == selected else { throw Problem.noAccount }
                var policy = AccountRefreshPolicy()
                let now = Date()
                let settings = try writer.read(MonitorSettings.self, key: "settings") ?? MonitorSettings()
                policy.failed(id: id, error: error, refreshSeconds: settings.refreshSeconds, now: now, provider: .codex)
                try writer.write(CodexReadFailure(error, policy: policy, id: id, now: now), key: CodexReadFailure.key(id))
                return UsageReport(try CodexUsageCache(database: writer, id: id))
            }
            guard try select(from: writer) == selected, snapshot.configurationID == id else { throw Problem.noAccount }
            try writer.save(AccountIdentity.preparing(snapshot, previous: latest.snapshot, configuration: selected))
            return UsageReport(try CodexUsageCache(database: writer, id: id), source: "provider")
        } catch let problem as Problem { throw problem }
        catch ProviderFailure.timedOut { return UsageReport(cache, error: "timedOut") }
        catch { return UsageReport(cache, error: "storage") }
    }
}
