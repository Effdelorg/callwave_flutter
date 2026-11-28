import Foundation

// Run with the production Foundation-only store source; no simulator needed:
// swiftc -parse-as-library tests/RemoteCancellationStoreTests.swift \
//   callwave_flutter_method_channel/Sources/callwave_flutter_method_channel/manager/RemoteCancellationStore.swift
@main
struct RemoteCancellationStoreTests {
  static func main() {
    let suiteName = "RemoteCancellationStoreTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }
    var nowMs: Int64 = 1_000_000
    func store() -> RemoteCancellationStore {
      RemoteCancellationStore(defaults: defaults, clock: { nowMs })
    }

    // Records are shared through UserDefaults and duplicates are reported.
    precondition(store().record(callId: "a"))
    precondition(!store().record(callId: "a"))
    precondition(store().contains(callId: "a"))
    precondition(!store().contains(callId: "b"))

    // Records expire after the TTL and can then be recorded again.
    nowMs += RemoteCancellationStore.ttlMs
    precondition(store().contains(callId: "a"))
    nowMs += 1
    precondition(!store().contains(callId: "a"))
    precondition(store().record(callId: "a"))

    // The oldest entries are dropped past the cap.
    for index in 0...RemoteCancellationStore.maxEntries {
      nowMs += 1
      store().record(callId: "call-\(index)")
    }
    precondition(!store().contains(callId: "a"))
    precondition(!store().contains(callId: "call-0"))
    precondition(store().contains(callId: "call-1"))
    precondition(store().contains(callId: "call-\(RemoteCancellationStore.maxEntries)"))

    // Corrupt values read as empty.
    defaults.set("not a dictionary", forKey: "callwave_flutter_remote_cancellations")
    precondition(!store().contains(callId: "call-1"))
    precondition(store().record(callId: "call-1"))

    print("RemoteCancellationStoreTests passed")
  }
}
