import Foundation
import Flutter

/// Routes native call events to the most recently attached Flutter listener.
///
/// Each Flutter engine in the process (the app's main engine, or a background
/// engine) attaches its own sink. Detaching one engine falls back to the
/// previous listener instead of cutting every engine off. Main queue only.
final class EventStreamBridge {
  private var sinks: [(token: Int, sink: FlutterEventSink)] = []
  private var nextToken = 0
  private let bufferStore: EventBufferStore

  init(bufferStore: EventBufferStore) {
    self.bufferStore = bufferStore
  }

  /// Returns a token identifying this listener for `detach(token:)`.
  @discardableResult
  func attach(_ sink: @escaping FlutterEventSink) -> Int {
    nextToken += 1
    sinks.append((token: nextToken, sink: sink))
    flushBuffered()
    return nextToken
  }

  func detach(token: Int?) {
    guard let token else { return }
    sinks.removeAll { $0.token == token }
    flushBuffered()
  }

  var hasListener: Bool {
    !sinks.isEmpty
  }

  func emit(_ event: CallEventPayload) {
    guard let sink = sinks.last?.sink else {
      bufferStore.enqueue(event)
      return
    }

    sink(event.toDictionary())
  }

  private func flushBuffered() {
    guard let sink = sinks.last?.sink else { return }
    let events = bufferStore.drain()
    for event in events {
      sink(event.toDictionary())
    }
  }
}
