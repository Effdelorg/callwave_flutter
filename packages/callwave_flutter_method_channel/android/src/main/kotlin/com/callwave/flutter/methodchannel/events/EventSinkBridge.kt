package com.callwave.flutter.methodchannel.events

import com.callwave.flutter.methodchannel.model.CallEventPayload
import io.flutter.plugin.common.EventChannel

/**
 * Routes native call events to the most recently attached Flutter listener.
 *
 * Each Flutter engine in the process (the app's main engine, or a background
 * messaging isolate) attaches its own sink. Detaching one engine falls back to
 * the previous listener instead of cutting every engine off. Main thread only.
 */
class EventSinkBridge(
    private val bufferStore: EventBufferStore,
) {
    private val sinks = ArrayList<EventChannel.EventSink>()

    @Volatile
    private var sink: EventChannel.EventSink? = null

    fun attach(eventSink: EventChannel.EventSink) {
        sinks.remove(eventSink)
        sinks.add(eventSink)
        sink = eventSink
        flushBuffered()
    }

    /** Detaches [eventSink]; the previously attached listener becomes active again. */
    fun detach(eventSink: EventChannel.EventSink?) {
        if (eventSink == null || !sinks.remove(eventSink)) {
            return
        }
        if (sink === eventSink) {
            sink = sinks.lastOrNull()
            flushBuffered()
        }
    }

    fun hasListener(): Boolean = sink != null

    fun emit(event: CallEventPayload) {
        val currentSink = sink
        if (currentSink == null) {
            bufferStore.enqueue(event)
            return
        }

        try {
            currentSink.success(event.toMap())
        } catch (_: Exception) {
            // A sink that throws is no longer a reliable foreground listener.
            // Hand the event to the previous listener, or buffer it if none.
            dropSink(currentSink)
            emit(event)
        }
    }

    private fun dropSink(eventSink: EventChannel.EventSink) {
        sinks.remove(eventSink)
        if (sink === eventSink) {
            sink = sinks.lastOrNull()
        }
    }

    private fun flushBuffered() {
        val currentSink = sink ?: return
        val buffered = bufferStore.drain()
        for ((index, event) in buffered.withIndex()) {
            try {
                currentSink.success(event.toMap())
            } catch (_: Exception) {
                dropSink(currentSink)
                requeueFrom(buffered, index)
                // Deliver the rest to the previous listener, if one is left.
                flushBuffered()
                return
            }
        }
    }

    private fun requeueFrom(events: List<CallEventPayload>, startIndex: Int) {
        for (index in startIndex until events.size) {
            bufferStore.enqueue(events[index])
        }
    }
}
