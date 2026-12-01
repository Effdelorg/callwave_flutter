import Foundation

// Compile with the production store, CallPayload, RemoteCancellationStore and
// JSONValueSanitizer sources. No simulator or Flutter framework is required.
@main
struct RemoteCancellationNotificationStoreTests {
  static func main() {
    let suite = "RemoteCancellationNotificationStoreTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    var now: Int64 = 1_000_000
    func store() -> RemoteCancellationNotificationStore {
      RemoteCancellationNotificationStore(defaults: defaults, clock: { now })
    }
    func payload(_ id: String = "incoming") -> CallPayload {
      CallPayload(dictionary: [
        "callId": id, "callerName": "Ava", "handle": "+123", "callType": "video",
        "extra": ["outcomeReason": "remote_cancelled", "nested": ["participants": ["a", "b"]]],
      ])!
    }

    // Pending work survives relaunch, denial and submission failure with metadata.
    store().prepare(payload: payload())
    let restored = store().pendingPayloads().first!
    precondition(restored.callerName == "Ava" && restored.handle == "+123")
    precondition(restored.callType == "video")
    precondition(restored.extra?["outcomeReason"] as? String == "remote_cancelled")
    precondition((restored.extra?["nested"] as? [String: Any])?["participants"] as? [String] == ["a", "b"])

    // Late terminal cleanup and duplicate incoming payloads cannot replace work.
    store().suppress(callId: "incoming")
    store().prepare(payload: CallPayload(dictionary: ["callId": "incoming", "callerName": "Replacement"])!)
    precondition(store().pendingPayloads().first?.callerName == "Ava")
    store().submitted(callId: "incoming")
    store().prepare(payload: payload())
    precondition(store().pendingPayloads().isEmpty)

    // Earlier outcomes win; an outgoing cancellation never becomes missed.
    for id in ["declined", "ended", "timeout", "missed", "connected", "outgoing"] {
      store().suppress(callId: id)
      store().prepare(payload: payload(id))
    }
    store().submitted(callId: "unknown")
    precondition(store().pendingPayloads().isEmpty)

    // Old IDs cannot affect work for a newer call.
    store().prepare(payload: payload("new"))
    store().suppress(callId: "old")
    precondition(store().pendingPayloads().map(\.callId) == ["new"])
    now += RemoteCancellationStore.ttlMs
    precondition(store().pendingPayloads().count == 1)
    now += 1
    precondition(store().pendingPayloads().isEmpty)

    // Bounded retention, including the submission/suppression tombstones.
    for index in 0...RemoteCancellationStore.maxEntries {
      now += 1
      store().prepare(payload: payload("call-\(index)"))
    }
    precondition(store().pendingPayloads().count == RemoteCancellationStore.maxEntries)
    precondition(!store().pendingPayloads().contains { $0.callId == "call-0" })

    defaults.set(Data("invalid".utf8), forKey: "callwave_flutter_remote_cancellation_notifications")
    precondition(store().pendingPayloads().isEmpty)
    store().prepare(payload: payload())
    precondition(store().pendingPayloads().count == 1)
    print("RemoteCancellationNotificationStoreTests passed")
  }
}
