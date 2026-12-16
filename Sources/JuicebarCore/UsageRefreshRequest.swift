import Foundation

/// A one-shot request to the running menu bar app. No account names, paths, usage or
/// credentials are sent over distributed notifications. The caller reads the result from SQLite.
package enum UsageRefreshRequest {
    package enum Result: String, Sendable {
        case updated, unavailable, failed, cooldown, timedOut, appUnavailable
    }

    /// A delayed request for an already replaced observation must not start another read.
    package static func key(id: String, observedAt: Date?) -> String {
        let version = observedAt.map { String($0.timeIntervalSinceReferenceDate.bitPattern) } ?? "missing"
        return stableID("\(id)|\(version)")
    }

    private static func channel(_ pid: Int32) -> Notification.Name {
        Notification.Name("app.juicebar.codex.refresh.\(pid)")
    }
    private static func reply(_ token: UUID) -> Notification.Name {
        Notification.Name("app.juicebar.codex.reply.\(token.uuidString)")
    }

    package static func observe(_ handler: @escaping @MainActor (String) async -> Result) -> NSObjectProtocol {
        let center = DistributedNotificationCenter.default()
        return center.addObserver(forName: channel(getpid()), object: nil, queue: .main) { note in
            guard let raw = note.object as? String, let token = UUID(uuidString: raw),
                  let key = note.userInfo?["key"] as? String else { return }
            Task { @MainActor in
                center.postNotificationName(reply(token), object: "accepted", userInfo: nil, deliverImmediately: true)
                let result = await handler(key)
                center.postNotificationName(reply(token), object: result.rawValue, userInfo: nil, deliverImmediately: true)
            }
        }
    }

    package static func send(pid: Int32, key: String) async -> Result {
        let center = DistributedNotificationCenter.default()
        let token = UUID()
        let (responses, continuation) = AsyncStream<Result>.makeStream()
        // An older app has no request handler. Fail promptly without a second provider read.
        let handshake = Task {
            try await Task.sleep(for: .seconds(2))
            continuation.yield(.appUnavailable)
        }
        let observer = center.addObserver(forName: reply(token), object: nil, queue: .main) { note in
            handshake.cancel()
            if let raw = note.object as? String, let result = Result(rawValue: raw) { continuation.yield(result) }
        }
        let timeout = Task {
            try await Task.sleep(for: .seconds(30))
            continuation.finish()
        }
        defer {
            handshake.cancel()
            timeout.cancel()
            center.removeObserver(observer)
            continuation.finish()
        }
        center.postNotificationName(channel(pid), object: token.uuidString,
                                    userInfo: ["key": key], deliverImmediately: true)
        for await response in responses { return response }
        return .timedOut
    }
}
