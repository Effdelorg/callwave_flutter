package com.callwave.flutter.methodchannel.manager

import org.junit.Assert.*
import org.junit.Test

class RemoteCancellationStoreTest {
    private class MemoryBacking : RemoteCancellationStore.Backing {
        var value: String? = null
        override fun read(): String? = value
        override fun write(value: String) {
            this.value = value
        }
    }

    private var nowMs = 1_000_000L
    private val backing = MemoryBacking()
    private fun store() = RemoteCancellationStore(backing) { nowMs }

    @Test fun recordIsSharedThroughBackingAndDuplicatesAreReported() {
        assertTrue(store().record("a"))
        assertFalse(store().record("a"))
        // A second instance (another engine) sees the same record.
        assertTrue(store().contains("a"))
        assertFalse(store().contains("b"))
    }

    @Test fun recordsExpireAfterTtl() {
        val store = store()
        store.record("a")
        nowMs += RemoteCancellationStore.TTL_MS
        assertTrue(store.contains("a"))
        nowMs += 1
        assertFalse(store.contains("a"))
        assertTrue(store.record("a"))
    }

    @Test fun oldestEntriesAreDroppedPastCap() {
        val store = store()
        for (index in 0..RemoteCancellationStore.MAX_ENTRIES) {
            nowMs += 1
            store.record("call-$index")
        }
        assertFalse(store.contains("call-0"))
        assertTrue(store.contains("call-1"))
        assertTrue(store.contains("call-${RemoteCancellationStore.MAX_ENTRIES}"))
    }

    @Test fun corruptBackingReadsAsEmpty() {
        backing.value = "not json"
        assertFalse(store().contains("a"))
        assertTrue(store().record("a"))
        assertTrue(store().contains("a"))
    }
}
