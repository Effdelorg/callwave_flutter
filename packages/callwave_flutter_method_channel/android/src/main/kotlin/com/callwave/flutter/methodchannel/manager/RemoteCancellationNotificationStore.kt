package com.callwave.flutter.methodchannel.manager

import android.content.Context
import com.callwave.flutter.methodchannel.model.CallPayload
import org.json.JSONArray
import org.json.JSONObject

/** Notification work and terminal outcomes, separate from legacy cancellation IDs.
 * Accessed only by the process-wide call manager on the main thread.
 */
internal class RemoteCancellationNotificationStore(
    private val backing: RemoteCancellationStore.Backing,
    private val clock: () -> Long = System::currentTimeMillis,
) {
    constructor(context: Context) : this(PreferencesBacking(context))

    fun prepare(payload: CallPayload) {
        val entries = load()
        if (entries.has(payload.callId)) return
        entries.put(payload.callId, JSONObject().apply {
            put("timestampMs", clock())
            put("state", "pending")
            put("payload", JSONObject(payload.toMethodArgs()))
        })
        save(entries)
    }

    /** First terminal outcome wins, including outgoing calls and user declines. */
    fun suppress(callId: String) {
        val entries = load()
        if (entries.has(callId)) return
        entries.put(callId, JSONObject().apply {
            put("timestampMs", clock())
            put("state", "suppressed")
        })
        save(entries)
    }

    fun submitted(callId: String) {
        val entries = load()
        val entry = entries.optJSONObject(callId) ?: return
        if (entry.optString("state") != "pending") return
        entry.put("state", "submitted")
        entry.remove("payload")
        save(entries)
    }

    fun pendingPayloads(): List<CallPayload> {
        val entries = load()
        return entries.keys().asSequence().mapNotNull { callId ->
            val entry = entries.optJSONObject(callId) ?: return@mapNotNull null
            if (entry.optString("state") != "pending") return@mapNotNull null
            val payload = entry.optJSONObject("payload") ?: return@mapNotNull null
            try {
                val decoded = decode(payload) as Map<*, *>
                val args = decoded.entries.associate { it.key.toString() to it.value }
                CallPayload.fromMethodArgs(args).takeIf { it.callId == callId }
            } catch (_: Exception) {
                null
            }
        }.toList()
    }

    private fun load(): JSONObject {
        val entries = try { JSONObject(backing.read() ?: "{}") } catch (_: Exception) { JSONObject() }
        for (id in entries.keys().asSequence().toList()) {
            val entry = entries.optJSONObject(id)
            val timestamp = entry?.optLong("timestampMs", 0L) ?: 0L
            val age = clock() - timestamp
            if (id.isBlank() || timestamp <= 0L || age > RemoteCancellationStore.TTL_MS ||
                age < -RemoteCancellationStore.TTL_MS ||
                entry?.optString("state") !in setOf("pending", "submitted", "suppressed")
            ) entries.remove(id)
        }
        return entries
    }

    private fun save(entries: JSONObject) {
        while (entries.length() > RemoteCancellationStore.MAX_ENTRIES) {
            val oldest = entries.keys().asSequence().minWithOrNull(
                compareBy<String> { entries.getJSONObject(it).getLong("timestampMs") }.thenBy { it },
            ) ?: break
            entries.remove(oldest)
        }
        backing.write(entries.toString())
    }

    private fun decode(value: Any?): Any? = when (value) {
        null, JSONObject.NULL -> null
        is JSONObject -> value.keys().asSequence().associateWith { decode(value.opt(it)) }
        is JSONArray -> (0 until value.length()).map { decode(value.opt(it)) }
        else -> value
    }

    private class PreferencesBacking(context: Context) : RemoteCancellationStore.Backing {
        private val preferences = context.getSharedPreferences(
            "callwave_flutter_remote_cancellation_notifications", Context.MODE_PRIVATE,
        )
        override fun read(): String? = preferences.getString("entries", null)
        override fun write(value: String) {
            check(preferences.edit().putString("entries", value).commit()) {
                "Could not persist remote cancellation notification state"
            }
        }
    }
}
