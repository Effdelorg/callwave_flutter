package com.callwave.flutter.methodchannel.manager

import com.callwave.flutter.methodchannel.model.CallPayload
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class RemoteCancellationNotificationStoreTest {
    private class MemoryBacking : RemoteCancellationStore.Backing {
        var value: String? = null
        override fun read() = value
        override fun write(value: String) { this.value = value }
    }

    private val backing = MemoryBacking()
    private var now = 1_000_000L
    private fun store() = RemoteCancellationNotificationStore(backing) { now }
    private fun payload(id: String = "incoming") = CallPayload.fromMethodArgs(mapOf(
        "callId" to id, "callerName" to "Ava", "handle" to "+123", "callType" to "video",
        "extra" to mapOf(
            "outcomeReason" to "remote_cancelled",
            "androidMissedCallNotificationText" to "Ava called you",
            "nested" to mapOf("participants" to listOf("a", "b")),
        ),
    ))

    @Test fun pendingWorkSurvivesRestartWithCallerAndCallbackMetadata() {
        store().prepare(payload())
        val restored = store().pendingPayloads().single()
        assertEquals(payload(), restored)
        // No success acknowledgement: denial or explicit failure must remain retryable.
        assertEquals(restored, store().pendingPayloads().single())
    }

    @Test fun submissionAndDuplicateDeliveryDoNotRepostEvenAfterDismissal() {
        store().prepare(payload())
        store().submitted("incoming")
        store().prepare(payload())
        assertTrue(store().pendingPayloads().isEmpty())
        assertFalse(backing.value!!.contains("+123")) // Release caller data after submission.
    }

    @Test fun earlierTerminalOutcomesAndOutgoingDirectionSuppressCancellationNotification() {
        for (outcome in listOf("declined", "ended", "timeout", "missed", "connected", "outgoing")) {
            store().suppress(outcome)
            store().prepare(payload(outcome))
        }
        assertTrue(store().pendingPayloads().isEmpty())
    }

    @Test fun lateTerminalCleanupCannotErasePendingCancellation() {
        store().prepare(payload())
        store().suppress("incoming")
        assertEquals("incoming", store().pendingPayloads().single().callId)
        store().prepare(payload().copy(callerName = "Replacement"))
        assertEquals("Ava", store().pendingPayloads().single().callerName)
    }

    @Test fun unknownIdsDoNotProduceFallbackNotificationsOrAffectAnotherCall() {
        store().submitted("unknown")
        assertTrue(store().pendingPayloads().isEmpty())
        store().prepare(payload("new"))
        store().suppress("old")
        assertEquals("new", store().pendingPayloads().single().callId)
    }

    @Test fun entriesExpireAndOldestEntriesAreEvicted() {
        store().prepare(payload("first"))
        now += RemoteCancellationStore.TTL_MS
        assertEquals(1, store().pendingPayloads().size)
        now++
        assertTrue(store().pendingPayloads().isEmpty())
        for (i in 0..RemoteCancellationStore.MAX_ENTRIES) {
            now++
            store().prepare(payload("call-$i"))
        }
        val ids = store().pendingPayloads().map { it.callId }
        assertEquals(RemoteCancellationStore.MAX_ENTRIES, ids.size)
        assertFalse(ids.contains("call-0"))
    }

    @Test fun corruptAndMismatchedPayloadsAreIgnored() {
        backing.value = "not json"
        assertTrue(store().pendingPayloads().isEmpty())
        store().prepare(payload())
        val json = JSONObject(backing.value!!)
        json.getJSONObject("incoming").getJSONObject("payload").put("callId", "other")
        backing.value = json.toString()
        assertTrue(store().pendingPayloads().isEmpty())
    }
}
