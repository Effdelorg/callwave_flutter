package com.callwave.flutter.methodchannel

import android.app.Activity
import android.content.Context
import android.content.Intent
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry

class CallwaveFlutterPlugin :
    FlutterPlugin,
    EventChannel.StreamHandler,
    ActivityAware,
    PluginRegistry.NewIntentListener {

    private var methodChannel: MethodChannel? = null
    private var eventChannel: EventChannel? = null
    private var methodHandler: CallwaveMethodHandler? = null
    private var activityBinding: ActivityPluginBinding? = null
    private var eventSink: EventChannel.EventSink? = null
    private var boundActivity: Activity? = null

    // Whether this engine drives call UI (bound an activity or listened to
    // events). A headless background engine does neither.
    private var isUiEngine = false

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        setup(binding.applicationContext, binding.binaryMessenger)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        methodChannel?.setMethodCallHandler(null)
        eventChannel?.setStreamHandler(null)
        CallwaveRuntime.eventSinkBridge.detach(eventSink)
        eventSink = null
        val remainingEngines = CallwaveRuntime.onEngineDetached()
        // The call manager is process-wide: a background engine going away must
        // not clear another engine's activity or stop that engine's ringback.
        if (boundActivity != null && CallwaveRuntime.callManager.activity === boundActivity) {
            CallwaveRuntime.callManager.activity = null
        }
        boundActivity = null
        if (isUiEngine || remainingEngines == 0) {
            CallwaveRuntime.callManager.stopOutgoingRingback()
        }
        methodChannel = null
        eventChannel = null
        methodHandler = null
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        eventSink = events
        isUiEngine = true
        CallwaveRuntime.eventSinkBridge.attach(events)
    }

    override fun onCancel(arguments: Any?) {
        CallwaveRuntime.eventSinkBridge.detach(eventSink)
        eventSink = null
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activityBinding = binding
        binding.addOnNewIntentListener(this)
        bindActivity(binding.activity)
    }

    override fun onDetachedFromActivityForConfigChanges() {
        activityBinding?.removeOnNewIntentListener(this)
        activityBinding = null
        bindActivity(null)
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        activityBinding = binding
        binding.addOnNewIntentListener(this)
        bindActivity(binding.activity)
    }

    override fun onDetachedFromActivity() {
        activityBinding?.removeOnNewIntentListener(this)
        activityBinding = null
        bindActivity(null)
    }

    override fun onNewIntent(intent: Intent): Boolean {
        return CallwaveRuntime.callManager.handleIncomingCallIntent(intent)
    }

    private fun setup(context: Context, messenger: io.flutter.plugin.common.BinaryMessenger) {
        CallwaveRuntime.ensureInitialized(context)
        CallwaveRuntime.onEngineAttached()
        methodHandler = CallwaveMethodHandler(CallwaveRuntime.callManager)

        methodChannel = MethodChannel(messenger, CallwaveConstants.METHOD_CHANNEL).also {
            it.setMethodCallHandler(methodHandler)
        }

        eventChannel = EventChannel(messenger, CallwaveConstants.EVENT_CHANNEL).also {
            it.setStreamHandler(this)
        }
    }

    private fun bindActivity(activity: Activity?) {
        val previousActivity = boundActivity
        boundActivity = activity
        methodHandler?.activity = activity
        if (activity != null) {
            isUiEngine = true
            CallwaveRuntime.callManager.activity = activity
        } else if (CallwaveRuntime.callManager.activity === previousActivity) {
            // Only clear the shared pointer if it still refers to this engine's activity.
            CallwaveRuntime.callManager.activity = null
        }
        CallwaveRuntime.callManager.handleIncomingCallIntent(activity?.intent)
    }
}
