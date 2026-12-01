import Foundation

/// Notification work and terminal outcomes, separate from legacy cancellation IDs.
/// Accessed only by the process-wide manager on the main queue.
final class RemoteCancellationNotificationStore {
  private let defaults: UserDefaults
  private let clock: () -> Int64
  private static let key = "callwave_flutter_remote_cancellation_notifications"

  init(
    defaults: UserDefaults = .standard,
    clock: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
  ) {
    self.defaults = defaults
    self.clock = clock
  }

  func prepare(payload: CallPayload) {
    var entries = load()
    guard entries[payload.callId] == nil else { return }
    entries[payload.callId] = [
      "timestampMs": clock(), "state": "pending",
      "payload": JSONValueSanitizer.sanitizeJSONObject(payload.dictionary),
    ]
    save(entries)
  }

  /// First terminal outcome wins, including outgoing calls and user declines.
  func suppress(callId: String) {
    var entries = load()
    guard entries[callId] == nil else { return }
    entries[callId] = ["timestampMs": clock(), "state": "suppressed"]
    save(entries)
  }

  func submitted(callId: String) {
    var entries = load()
    guard var entry = entries[callId], entry["state"] as? String == "pending" else { return }
    entry["state"] = "submitted"
    entry.removeValue(forKey: "payload")
    entries[callId] = entry
    save(entries)
  }

  func pendingPayloads() -> [CallPayload] {
    load().compactMap { callId, entry in
      guard entry["state"] as? String == "pending",
        let dictionary = entry["payload"] as? [String: Any],
        let payload = CallPayload(dictionary: dictionary), payload.callId == callId
      else { return nil }
      return payload
    }
  }

  private func load() -> [String: [String: Any]] {
    guard let data = defaults.data(forKey: Self.key),
      let object = try? JSONSerialization.jsonObject(with: data),
      let entries = object as? [String: [String: Any]] else { return [:] }
    return entries.filter { callId, entry in
      guard !callId.isEmpty, let timestamp = (entry["timestampMs"] as? NSNumber)?.int64Value,
        timestamp > 0, let state = entry["state"] as? String,
        ["pending", "submitted", "suppressed"].contains(state) else { return false }
      let age = clock() - timestamp
      return age <= RemoteCancellationStore.ttlMs && age >= -RemoteCancellationStore.ttlMs
    }
  }

  private func save(_ entries: [String: [String: Any]]) {
    var bounded = entries
    while bounded.count > RemoteCancellationStore.maxEntries {
      guard let oldest = bounded.keys.min(by: {
        let left = (bounded[$0]?["timestampMs"] as? NSNumber)?.int64Value ?? 0
        let right = (bounded[$1]?["timestampMs"] as? NSNumber)?.int64Value ?? 0
        return left == right ? $0 < $1 : left < right
      }) else { break }
      bounded.removeValue(forKey: oldest)
    }
    guard let data = try? JSONSerialization.data(withJSONObject: bounded) else { return }
    defaults.set(data, forKey: Self.key)
    defaults.synchronize()
  }
}
