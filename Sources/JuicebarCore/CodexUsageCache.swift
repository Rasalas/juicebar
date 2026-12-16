import Foundation
import Darwin

/// Only a classification and the policy deadline cross process boundaries. Never persist provider errors.
package struct CodexReadFailure: Codable, Equatable, Sendable {
    package enum Reason: String, Codable, Sendable {
        case authentication, missingExecutable, timedOut, rateLimited, unavailable
    }
    package let reason: Reason
    package let failedAt: Date
    package let retryAt: Date

    package static func key(_ id: String) -> String { "codex-retry-" + stableID(id) }

    package init(_ error: Error, policy: AccountRefreshPolicy, id: String, now: Date) {
        switch error {
        case ProviderFailure.authentication: reason = .authentication
        case ProviderFailure.missingExecutable: reason = .missingExecutable
        case ProviderFailure.timedOut: reason = .timedOut
        case ProviderFailure.rateLimited: reason = .rateLimited
        default: reason = .unavailable
        }
        failedAt = now
        retryAt = policy.nextAttempt(id: id) ?? now
    }

    package var providerError: ProviderFailure {
        switch reason {
        case .authentication: return .authentication
        case .missingExecutable: return .missingExecutable("codex")
        case .timedOut: return .timedOut
        case .rateLimited: return .rateLimited(retryAt.timeIntervalSince(failedAt))
        case .unavailable: return .network
        }
    }

    package func blocks(force: Bool, now: Date) -> Bool {
        now < retryAt && (!force || reason == .rateLimited)
    }
}

package struct CodexUsageCache: Sendable {
    package let snapshot: AccountSnapshot?
    package let failure: CodexReadFailure?

    package func changed(since previous: Self) -> Bool {
        snapshot?.observedAt != previous.snapshot?.observedAt || failure != previous.failure
    }

    package init(database: HistoryDatabase?, id: String) throws {
        let latest = try database?.history(account: id, limit: 1).last
        guard latest == nil || latest?.configurationID == id else { throw ProviderFailure.invalidData(tr("Der lokale Verlauf konnte nicht gelesen werden.")) }
        snapshot = latest
        let lastFailure = try database?.read(CodexReadFailure.self, key: CodexReadFailure.key(id))
        failure = lastFailure.flatMap { $0.failedAt > (latest?.observedAt ?? .distantPast) ? $0 : nil }
    }
}

/// One lock per account, held through publication, never a SQLite transaction across a network read.
/// A process exit releases the lock. Waiters re-read the cache after acquiring it.
package final class CodexReadLock: Sendable {
    private let descriptor: Int32
    private init(_ descriptor: Int32) { self.descriptor = descriptor }
    deinit { close(descriptor) }

    package static func acquire(directory: URL, id: String) async throws -> CodexReadLock {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let path = directory.appendingPathComponent("codex-" + stableID(id) + ".lock").path
        let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw ProviderFailure.unavailable(tr("Der lokale Verlauf ist momentan nicht verfügbar.")) }
        let lock = CodexReadLock(fd)
        let deadline = ContinuousClock.now.advanced(by: .seconds(25))
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK else { throw ProviderFailure.unavailable(tr("Der lokale Verlauf ist momentan nicht verfügbar.")) }
            guard ContinuousClock.now < deadline else { throw ProviderFailure.timedOut }
            try await Task.sleep(for: .milliseconds(50))
        }
        return lock
    }
}
