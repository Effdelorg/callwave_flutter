import Foundation

/// Persisted set of call IDs the remote party cancelled before they connected.
///
/// Backed by `UserDefaults`, so every Flutter engine in the process (foreground
/// and background isolates) reads the same record, and the record survives
/// relaunches. Records expire after `ttlMs`; at most `maxEntries` are kept.
final class RemoteCancellationStore {
  static let ttlMs: Int64 = 24 * 60 * 60 * 1000
  static let maxEntries = 100

  private let defaults: UserDefaults
  private let clock: () -> Int64
  private let lock = NSLock()

  init(
    defaults: UserDefaults = .standard,
    clock: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
  ) {
    self.defaults = defaults
    self.clock = clock
  }

  /// Records `callId`. Returns `false` when it was already recorded.
  @discardableResult
  func record(callId: String) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    var entries = loadAll().filter { !isExpired($0.value) }
    guard entries[callId] == nil else {
      return false
    }
    entries[callId] = clock()
    while entries.count > Self.maxEntries {
      guard let oldest = entries.min(by: { $0.value < $1.value })?.key else { break }
      entries.removeValue(forKey: oldest)
    }
    defaults.set(entries.mapValues { NSNumber(value: $0) }, forKey: Self.key)
    // Flush now: a background launch may be suspended or killed right after
    // recording, and the next incoming push must still see the record.
    defaults.synchronize()
    return true
  }

  func contains(callId: String) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard let recordedAtMs = loadAll()[callId] else {
      return false
    }
    return !isExpired(recordedAtMs)
  }

  private func loadAll() -> [String: Int64] {
    guard let raw = defaults.dictionary(forKey: Self.key) else {
      return [:]
    }
    var entries: [String: Int64] = [:]
    for (callId, value) in raw {
      guard !callId.isEmpty, let recordedAtMs = (value as? NSNumber)?.int64Value, recordedAtMs > 0 else {
        continue
      }
      entries[callId] = recordedAtMs
    }
    return entries
  }

  private func isExpired(_ recordedAtMs: Int64) -> Bool {
    let ageMs = clock() - recordedAtMs
    // Tolerate small clock changes backwards; drop wildly skewed entries.
    return ageMs > Self.ttlMs || ageMs < -Self.ttlMs
  }

  private static let key = "callwave_flutter_remote_cancellations"
}
