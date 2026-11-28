package com.callwave.flutter.methodchannel.manager

import android.content.Context
import org.json.JSONObject

/**
 * Persisted set of call IDs the remote party cancelled before they connected.
 *
 * Backed by [android.content.SharedPreferences], so every Flutter engine in the
 * process (foreground and background isolates) reads the same record, and the
 * record survives process death. Records expire after [TTL_MS]; at most
 * [MAX_ENTRIES] are kept.
 */
internal class RemoteCancellationStore(
    private val backing: Backing,
    private val clock: () -> Long = System::currentTimeMillis,
) {
    constructor(context: Context) : this(SharedPreferencesBacking(context))

    interface Backing {
        fun read(): String?
        fun write(value: String)
    }

    /** Records [callId]. Returns `false` when it was already recorded. */
    @Synchronized
    fun record(callId: String): Boolean {
        val entries = loadAll().filterValues { !isExpired(it) }.toMutableMap()
        if (entries.containsKey(callId)) {
            return false
        }
        entries[callId] = clock()
        while (entries.size > MAX_ENTRIES) {
            val oldest = entries.minByOrNull { it.value }?.key ?: break
            entries.remove(oldest)
        }
        save(entries)
        return true
    }

    @Synchronized
    fun contains(callId: String): Boolean {
        val recordedAtMs = loadAll()[callId] ?: return false
        return !isExpired(recordedAtMs)
    }

    private fun loadAll(): Map<String, Long> {
        val raw = backing.read() ?: return emptyMap()
        return try {
            val json = JSONObject(raw)
            val entries = HashMap<String, Long>()
            for (key in json.keys()) {
                val recordedAtMs = json.optLong(key, 0L)
                if (key.isNotBlank() && recordedAtMs > 0L) {
                    entries[key] = recordedAtMs
                }
            }
            entries
        } catch (_: Throwable) {
            emptyMap()
        }
    }

    private fun save(entries: Map<String, Long>) {
        val json = JSONObject()
        for ((callId, recordedAtMs) in entries) {
            json.put(callId, recordedAtMs)
        }
        backing.write(json.toString())
    }

    private fun isExpired(recordedAtMs: Long): Boolean {
        val ageMs = clock() - recordedAtMs
        // Tolerate small clock changes backwards; drop wildly skewed entries.
        return ageMs > TTL_MS || ageMs < -TTL_MS
    }

    private class SharedPreferencesBacking(context: Context) : Backing {
        private val sharedPreferences =
            context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

        override fun read(): String? = sharedPreferences.getString(KEY_ENTRIES, null)

        override fun write(value: String) {
            // commit(): a background isolate may be torn down right after recording.
            sharedPreferences.edit().putString(KEY_ENTRIES, value).commit()
        }
    }

    companion object {
        private const val PREFS_NAME = "callwave_flutter_remote_cancellations"
        private const val KEY_ENTRIES = "entries"
        internal const val TTL_MS = 24L * 60L * 60L * 1000L
        internal const val MAX_ENTRIES = 100
    }
}
