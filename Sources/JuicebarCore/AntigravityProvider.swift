import Foundation

/// Subscription authentication and all network requests stay inside Google's CLI.
public struct AntigravityProvider: UsageProvider {
    public init() {}

    public func read(configuration: AccountConfiguration, includeHistory: Bool) async throws -> AccountSnapshot {
        let task = Task.detached(priority: .utility) {
            let paths = Self.candidates(custom: configuration.executablePath)
            return try Self.read(configuration: configuration, candidates: paths)
        }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    public static var isInstalled: Bool { !candidates(custom: "").isEmpty }

    static func candidates(custom: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        let fm = FileManager.default
        if !custom.isEmpty {
            let path = NSString(string: custom).expandingTildeInPath
            return fm.isExecutableFile(atPath: path) ? [URL(fileURLWithPath: path)] : []
        }
        var paths = [home.appendingPathComponent(".local/bin/agy"), URL(fileURLWithPath: "/opt/homebrew/bin/agy"),
                     URL(fileURLWithPath: "/usr/local/bin/agy")].filter { fm.isExecutableFile(atPath: $0.path) }
        #if arch(arm64)
        let platform = "darwin-arm64"
        #else
        let platform = "darwin-x64"
        #endif
        if let managed = managedExecutable(in: home.appendingPathComponent(".t3/tools/antigravity-acp/\(platform)")) {
            paths.append(managed)
        }
        return paths
    }

    /// Follow T3 Code's active, completed release on every refresh. Never scan old versions,
    /// accept arbitrary paths from the manifest, or access T3's profiles and credentials.
    static func managedExecutable(in root: URL) -> URL? {
        func manifest(_ url: URL) -> [String: Any]? {
            guard let data = try? LocalProviderFile.read(url, limit: 4096) else { return nil }
            return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        }
        guard let id = manifest(root.appendingPathComponent("active.json"))?["releaseId"] as? String,
              id.utf8.count == 64, id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        let directory = root.appendingPathComponent("versions/\(id)")
        let binary = directory.appendingPathComponent("antigravity")
        guard let record = manifest(directory.appendingPathComponent(".install-complete.json")),
              record["releaseId"] as? String == id, let executable = record["executable"] as? [String: Any],
              executable["name"] as? String == "antigravity",
              let size = JSONValue.number(executable["bytes"]), size > 0,
              binary.resolvingSymlinksInPath() == root.resolvingSymlinksInPath().appendingPathComponent("versions/\(id)/antigravity"),
              let info = try? binary.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isExecutableKey]),
              info.isRegularFile == true, info.isExecutable == true, info.fileSize == Int(exactly: size) else { return nil }
        return binary
    }

    static func supportsUsage(_ version: String) -> Bool {
        let parts = version.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, let major = Int(parts[0]), let minor = Int(parts[1]), let patch = Int(parts[2]),
              major >= 0, minor >= 0, patch >= 0 else { return false }
        return (major, minor, patch) >= (1, 5, 22)
    }

    static func read(configuration: AccountConfiguration, candidates: [URL]) throws -> AccountSnapshot {
        guard !candidates.isEmpty else { throw ProviderFailure.missingExecutable("agy") }
        // Keep ambient API keys, alternate Google authentication modes and project settings out.
        let allowed = ["HOME", "USER", "LOGNAME", "LANG", "TMPDIR", "SSL_CERT_FILE", "SSL_CERT_DIR", "HTTPS_PROXY", "NO_PROXY"]
        var environment = ProcessInfo.processInfo.environment.filter { allowed.contains($0.key) }
        environment["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"
        for executable in candidates {
            let version = try ProcessClient.run(executable: executable, arguments: ["--version"], environment: environment,
                                                timeout: 5, maximumResponseBytes: 1024)
            guard version.success, supportsUsage(String(decoding: version.output, as: UTF8.self)) else { continue }
            let result = try ProcessClient.run(executable: executable, arguments: ["usage", "--json"], environment: environment,
                                               timeout: 25, maximumResponseBytes: 256 * 1024)
            // Never retry with another installation after a real quota request.
            guard result.success else {
                let message = result.diagnostics.lowercased()
                if message.contains("rate limit") || message.contains("429") { throw ProviderFailure.rateLimited(900) }
                if message.contains("please sign in") || message.contains("api key") {
                    throw ProviderFailure.needsSetup(tr("Für die Antigravity-Limits mit einem Google-Konto in agy anmelden und erneut aktualisieren."))
                }
                throw ProviderFailure.unavailable(tr("Antigravity konnte die Limits nicht abrufen. Prüfe im Terminal, ob agy usage funktioniert."))
            }
            return try ProviderParsing.antigravity(result.output, configuration: configuration)
        }
        throw ProviderFailure.needsSetup(tr("Antigravity benötigt agy ab 1.5.22. Im Terminal agy update ausführen oder eine aktuelle CLI auswählen."))
    }
}

extension ProviderParsing {
    static func antigravity(_ data: Data, configuration: AccountConfiguration, now: Date = Date()) throws -> AccountSnapshot {
        let invalid = ProviderFailure.invalidData(tr("Antigravity hat keine lesbaren Limitwerte geliefert."))
        guard let response = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              response["status"] as? String == "SUCCESS", let command = response["command"] as? [String: Any],
              command["name"] as? String == "usage", let body = command["data"] as? [String: Any],
              let groups = body["groups"] as? [[String: Any]] else { throw invalid }
        var windows: [QuotaWindow] = [], ids = Set<String>()
        for group in groups {
            let name = (group["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let label = ["Gemini Models": "Gemini", "Claude and GPT models": "Claude/GPT"][name] ?? (name.isEmpty ? "Antigravity" : name)
            for bucket in group["buckets"] as? [[String: Any]] ?? [] {
                // Some quotas are counts only. There is no percentage to infer from those.
                guard bucket["remaining_fraction"] != nil else { continue }
                guard let id = bucket["id"] as? String, !id.isEmpty, ids.insert(id).inserted,
                      let remaining = JSONValue.number(bucket["remaining_fraction"]), (0...1).contains(remaining) else { throw invalid }
                let kind: QuotaLimitKind, duration: TimeInterval?, title: String
                switch bucket["window"] as? String {
                case "5h": kind = .short; duration = 18000; title = tr("5 Stunden")
                case "weekly": kind = .weekly; duration = 604800; title = tr("Woche")
                default: kind = .unknown; duration = nil; title = bucket["name"] as? String ?? tr("Weiteres Limit")
                }
                // The Unix epoch denotes an unused window that has not started yet.
                let reset = JSONValue.date(bucket["reset_time"]).flatMap { $0.timeIntervalSince1970 > 0 ? $0 : nil }
                windows.append(QuotaWindow(id: id, title: "\(label) · \(title)", usedPercent: 100 - remaining * 100,
                                           resetsAt: reset, duration: duration, supportsPace: duration != nil,
                                           kind: kind, scope: .model))
            }
        }
        guard !windows.isEmpty else { throw invalid }
        return AccountSnapshot(configurationID: configuration.id, identity: AccountIdentity.fallback(for: configuration),
                               observedAt: now, source: "Antigravity · agy usage", windows: QuotaOrder.windows(windows))
    }
}
