import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:callwave_flutter_platform_interface/callwave_flutter_platform_interface.dart'
    as platform;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'config/callwave_configuration.dart';
import 'engine/call_session.dart';
import 'engine/callwave_engine.dart';
import 'enums/call_event_type.dart';
import 'enums/call_session_state.dart';
import 'enums/call_startup_action_type.dart';
import 'enums/call_type.dart';
import 'enums/post_call_behavior.dart';
import 'enums/ringback_start_mode.dart';
import 'models/call_accept_decision.dart';
import 'models/background_incoming_call_validation_request.dart';
import 'models/call_data.dart';
import 'models/call_event.dart';
import 'models/call_event_extra_keys.dart';
import 'models/call_startup_action.dart';
import 'models/call_startup_route_decision.dart';

class CallwaveFlutter {
  CallwaveFlutter._();

  static final CallwaveFlutter instance = CallwaveFlutter._();
  static const Duration _sessionCleanupDelay = Duration(seconds: 3);

  platform.CallwaveFlutterPlatform get _platform =>
      platform.CallwaveFlutterPlatform.instance;
  final Map<String, CallSession> _sessions = <String, CallSession>{};
  final Map<String, void Function()> _sessionListeners =
      <String, void Function()>{};
  final Map<String, Timer> _sessionCleanupTimers = <String, Timer>{};
  final Map<String, int> _syncedConnectedAtMsByCallId = <String, int>{};
  final Map<String, int> _acceptFlowVersions = <String, int>{};
  final Map<String, CallEventType> _terminalEventTypesByCallId =
      <String, CallEventType>{};
  final Set<String> _acceptValidationsInFlight = <String>{};
  final Set<String> _announcedRoutableSessions = <String>{};
  final StreamController<CallSession> _sessionController =
      StreamController<CallSession>.broadcast();

  StreamSubscription<CallEvent>? _engineEventSubscription;
  CallwaveEngine? _engine;
  IncomingCallHandling _incomingCallHandling =
      const IncomingCallHandling.realtime();
  BackgroundIncomingCallValidator? _backgroundIncomingCallValidator;
  BackgroundIncomingCallDeclineValidator?
      _backgroundIncomingCallDeclineValidator;

  Stream<CallEvent> get events {
    return _platform.events.map((dto) {
      return CallEvent(
        callId: dto.callId,
        type: _eventTypeFromDto(dto.type),
        timestamp: DateTime.fromMillisecondsSinceEpoch(dto.timestampMs),
        extra: dto.extra,
      );
    });
  }

  /// Applies a new engine/configuration pair and resets any in-memory session
  /// state tracked by the singleton.
  ///
  /// Reconfiguring during an active call intentionally disposes existing
  /// sessions so apps should treat this as startup/setup, not an in-call mode
  /// toggle.
  void configure(CallwaveConfiguration configuration) {
    _disposeAllSessions();
    _syncedConnectedAtMsByCallId.clear();
    _acceptFlowVersions.clear();
    _terminalEventTypesByCallId.clear();
    _acceptValidationsInFlight.clear();
    _announcedRoutableSessions.clear();
    _engine = configuration.engine;
    _incomingCallHandling = configuration.incomingCallHandling;
    _backgroundIncomingCallValidator =
        configuration.backgroundIncomingCallValidator;
    _backgroundIncomingCallDeclineValidator =
        configuration.backgroundIncomingCallDeclineValidator;
    final previousSubscription = _engineEventSubscription;
    _engineEventSubscription = null;
    unawaited(previousSubscription?.cancel());
    _engineEventSubscription = events.listen(
      _onEngineEvent,
      onError: _onEngineEventStreamError,
    );
    unawaited(
      _syncBackgroundIncomingCallValidatorRegistration().catchError(
        (Object error, StackTrace stackTrace) {
          Zone.current.handleUncaughtError(error, stackTrace);
        },
      ),
    );
  }

  void setEngine(CallwaveEngine engine) {
    configure(CallwaveConfiguration(engine: engine));
  }

  bool get hasEngine => _engine != null;

  Stream<CallSession> get sessions => _sessionController.stream;

  CallSession? getSession(String callId) => _sessions[callId];

  /// Snapshot of non-terminal sessions currently tracked in memory.
  ///
  /// Useful for startup hydration when listeners attach after sessions were
  /// created (for example, cold-start restore before widget tree mount).
  List<CallSession> get activeSessions {
    return _sessions.values.where((session) => !session.isEnded).toList(
          growable: false,
        );
  }

  CallSession createSession({
    required CallData callData,
    required bool isOutgoing,
    CallSessionState initialState = CallSessionState.idle,
    DateTime? initialConnectedAt,
  }) {
    _requireEngineConfigured();
    final existing = _sessions[callData.callId];
    if (existing != null) {
      if (existing.isEnded) {
        _disposeSession(callData.callId);
      } else {
        existing.updateCallData(callData);
        if (initialConnectedAt != null) {
          existing.restoreConnectedTimeline(initialConnectedAt);
        }
        _reconcileSessionState(existing, initialState);
        return existing;
      }
    }

    _terminalEventTypesByCallId.remove(callData.callId);

    late final CallSession session;
    session = CallSession(
      callData: callData,
      isOutgoing: isOutgoing,
      initialState: initialState,
      initialConnectedAt: initialConnectedAt,
      engineProvider: () => _engine,
      acceptNative: acceptCall,
      declineNative: declineCall,
      endNative: endCall,
      startOutgoingNative: showOutgoingCall,
      allowOutgoingRingbackNative: (requestId) async {
        if (!identical(_sessions[callData.callId], session)) return;
        await allowOutgoingRingback(session.callId, requestId: requestId);
      },
      reportOutgoingScreenHidden: (requestId) async {
        if (!identical(_sessions[callData.callId], session)) return;
        await reportOutgoingCallScreenHidden(
          session.callId,
          requestId: requestId,
        );
      },
      reportOutgoingScreenVisible: (requestId) async {
        if (!identical(_sessions[callData.callId], session)) return;
        await reportOutgoingCallScreenVisible(
          session.callId,
          requestId: requestId,
        );
      },
    );

    _sessions[callData.callId] = session;
    void listener() => _onSessionChanged(callData.callId);
    _sessionListeners[callData.callId] = listener;
    session.addListener(listener);
    if (_isRoutableSessionState(initialState)) {
      _announcedRoutableSessions.add(callData.callId);
    }
    _sessionController.add(session);
    return session;
  }

  /// Restores active sessions from native state (syncs events, creates sessions).
  ///
  /// Prefer [prepareStartupRouteDecision] in `main()` before `runApp()` — it
  /// calls this and returns a route decision. If you call this directly, pass
  /// [CallwaveScope.preRoutedCallIds] for any call you route yourself to avoid
  /// double navigation (startup route + auto-push).
  Future<void> restoreActiveSessions() async {
    _requireEngineConfigured();
    final snapshots = await _platform.getActiveCallEventSnapshots();
    if (snapshots.isNotEmpty) {
      final orderedSnapshots = snapshots.toList(growable: false)
        ..sort((a, b) => a.timestampMs.compareTo(b.timestampMs));
      for (final snapshot in orderedSnapshots) {
        await _applySnapshotEvent(snapshot);
      }
    } else {
      // Fallback for platform implementations that only support event replay.
      await _platform.syncActiveCallsToEvents();
      await Future<void>.delayed(Duration.zero);
    }

    final activeCallIds = await getActiveCallIds();
    for (final callId in activeCallIds) {
      final existing = _sessions[callId];
      if (existing != null) {
        if (existing.isEnded) {
          _disposeSession(callId);
        } else {
          if (existing.state == CallSessionState.idle) {
            _reconcileSessionState(existing, CallSessionState.connecting);
          }
          continue;
        }
      }
      createSession(
        callData: _fallbackCallData(callId),
        isOutgoing: false,
        initialState: CallSessionState.connecting,
      );
    }
  }

  Future<void> _applySnapshotEvent(platform.CallEventDto snapshot) async {
    final event = CallEvent(
      callId: snapshot.callId,
      type: _eventTypeFromDto(snapshot.type),
      timestamp: DateTime.fromMillisecondsSinceEpoch(snapshot.timestampMs),
      extra: snapshot.extra,
    );

    switch (event.type) {
      case CallEventType.incoming:
        final session = _ensureSessionFromEvent(
          event: event,
          isOutgoing: false,
          initialState: CallSessionState.ringing,
        );
        await session.applyNativeEvent(event);
        return;
      case CallEventType.accepted:
        if (_isRestoredOngoingEvent(event.extra)) {
          final session = _ensureRestoredOngoingSession(
            event: event,
            isOutgoing: false,
          );
          await _beginRestoredOngoingSession(session);
          return;
        }
        final session = _ensureSessionFromEvent(
          event: event,
          isOutgoing: false,
          initialState: _acceptedInitialState(event.extra),
        );
        await _handleAcceptedEvent(session, event);
        return;
      case CallEventType.started:
        if (_isRestoredOngoingEvent(event.extra)) {
          final session = _ensureRestoredOngoingSession(
            event: event,
            isOutgoing: true,
          );
          await _beginRestoredOngoingSession(session);
          return;
        }
        final session = _ensureSessionFromEvent(
          event: event,
          isOutgoing: true,
          initialState: CallSessionState.connecting,
        );
        await session.applyNativeEvent(event);
        return;
      case CallEventType.declined:
      case CallEventType.ended:
      case CallEventType.timeout:
      case CallEventType.missed:
      case CallEventType.callback:
        return;
    }
  }

  /// Restores active sessions and returns startup route recommendation.
  ///
  /// Intended for `main()` before `runApp()` to decide initial route.
  Future<CallStartupRouteDecision> prepareStartupRouteDecision() async {
    await restoreActiveSessions();
    final pendingStartupAction = await _takePendingStartupAction();
    final startupSession = _selectStartupRouteSession(activeSessions);
    if (startupSession == null || !_shouldOpenStartupSession(startupSession)) {
      if (pendingStartupAction != null) {
        return CallStartupRouteDecision.pendingAction(pendingStartupAction);
      }
      return const CallStartupRouteDecision.home();
    }
    return CallStartupRouteDecision.call(
      callId: startupSession.callId,
      sessionState: startupSession.state,
    );
  }

  Future<void> showIncomingCall(CallData data) {
    return _platform.showIncomingCall(
      _toDtoWithStrategy(
        data,
        incomingAcceptStrategy:
            _incomingCallHandling is RealtimeIncomingCallHandling
                ? platform.IncomingAcceptStrategy.openImmediately
                : platform.IncomingAcceptStrategy.deferOpenUntilConfirmed,
      ),
    );
  }

  Future<void> showOutgoingCall(CallData data) {
    return _platform.showOutgoingCall(_toDto(data));
  }

  /// Grants permission for a captured outgoing attempt. Prefer CallSession.allowOutgoingRingback.
  Future<void> allowOutgoingRingback(
    String callId, {
    required String requestId,
  }) => _platform.allowOutgoingRingback(callId, requestId: requestId);

  /// Reports a hidden screen for raw-event integrations. Does not pause playback.
  Future<void> reportOutgoingCallScreenHidden(
    String callId, {
    required String requestId,
  }) => _platform.reportOutgoingCallScreenHidden(callId, requestId: requestId);

  /// Reports completed outgoing screen navigation for raw-event integrations.
  /// Capture [requestId] from the started event's
  /// [CallEventExtraKeys.outgoingRingbackRequestId]. Session integrations should
  /// use [CallSession.setCallScreenVisible] or `CallwaveCallScreenReady`.
  Future<void> reportOutgoingCallScreenVisible(
    String callId, {
    required String requestId,
  }) {
    return _platform.reportOutgoingCallScreenVisible(
      callId,
      requestId: requestId,
    );
  }

  /// Accepts an active incoming call.
  ///
  /// The returned future fails if [callId] does not map to an active incoming
  /// call on the current platform runtime.
  Future<void> acceptCall(String callId) {
    return _platform.acceptCall(callId);
  }

  /// Marks an accepted call as confirmed so native UI can proceed.
  ///
  /// Call after validation allows the call. Fails if [callId] is unknown.
  Future<void> confirmAcceptedCall(String callId) {
    return _platform.confirmAcceptedCall(callId);
  }

  /// Declines an active incoming call.
  ///
  /// The returned future fails if [callId] does not map to an active incoming
  /// call on the current platform runtime.
  Future<void> declineCall(String callId) {
    return _platform.declineCall(callId);
  }

  Future<void> endCall(String callId) {
    _invalidateAcceptFlow(callId);
    return _platform.endCall(callId);
  }

  /// Marks a call as missed. [extra] can include [CallEventExtraKeys.outcomeReason].
  Future<void> markMissed(String callId, {Map<String, dynamic>? extra}) {
    _invalidateAcceptFlow(callId);
    return _platform.markMissed(callId, extra: extra);
  }

  /// Stops [callId] because the remote party hung up before it connected,
  /// for example when the app receives a silent `call_cancelled` push.
  ///
  /// While the call is ringing or connecting this stops the ringtone, closes
  /// the native incoming UI (Android notification / full-screen activity, iOS
  /// CallKit) and the Flutter [CallSession], and emits a single
  /// [CallEventType.ended] event whose [CallEventExtraKeys.outcomeReason] is
  /// [CallEventExtraKeys.outcomeReasonRemoteCancelled]. Incoming calls show a
  /// missed-call notification; outgoing calls do not. Post-call behavior is
  /// not applied.
  ///
  /// The cancellation is remembered natively, shared by every isolate, and
  /// checked before incoming presentation, accept confirmation, and
  /// restoration, so it also works when the cancellation arrives before the
  /// incoming push. Safe to call from a background messaging isolate without
  /// [configure].
  ///
  /// A call that already connected is left alone and not recorded: end it
  /// through the ordinary hangup flow. Repeated calls have no further effect.
  ///
  /// Returns `true` when an active call was closed by this call.
  ///
  /// On iOS, an incoming call shown later for a cancelled [callId] is still
  /// reported to CallKit and ended immediately, because PushKit requires every
  /// VoIP push to report a call.
  Future<bool> cancelCallRemotely(String callId) async {
    final session = _sessions[callId];
    if (session != null && !session.isEnded && _hasConnected(session)) {
      return false;
    }
    final closedNatively = await _platform.cancelCallRemotely(callId);
    final closedSession = await _closeSessionIfRemotelyCancelled(callId);
    return closedNatively || closedSession;
  }

  /// Whether [callId] was recorded by [cancelCallRemotely] (in any isolate).
  Future<bool> isCallRemotelyCancelled(String callId) {
    return _platform.isCallRemotelyCancelled(callId);
  }

  /// Applies a recorded remote cancellation to [callId] if it has not
  /// connected, closing its pre-connect [CallSession] and native call.
  ///
  /// Use when the cancellation may have been recorded by another isolate.
  /// Returns `true` when [callId] is remotely cancelled and not connected.
  ///
  /// The local session ends with [CallSession.isRemotelyCancelled] set and
  /// [CallwaveEngine.onEndCall] runs. [events] emits an `ended` event only if
  /// the native call was still active; if the native call already closed and
  /// its event went to another isolate, nothing new is emitted here.
  Future<bool> reconcileRemoteCancellation(String callId) async {
    if (_isConnectedSession(callId)) {
      return false;
    }
    if (!await _platform.isCallRemotelyCancelled(callId)) {
      return false;
    }
    if (_isConnectedSession(callId)) {
      return false;
    }
    // Idempotent: closes the native call only if it is still pre-connect.
    await _platform.cancelCallRemotely(callId);
    await _closeSessionIfRemotelyCancelled(callId);
    return !_isConnectedSession(callId);
  }

  /// Runs [reconcileRemoteCancellation] for every current session and native
  /// call. Call when the app opens or resumes. See [reconcileRemoteCancellation]
  /// for when [events] emits.
  Future<void> reconcileRemoteCancellations() async {
    final callIds = <String>{
      for (final session in _sessions.values)
        if (!session.isEnded) session.callId,
      ...await getActiveCallIds(),
    };
    for (final callId in callIds) {
      await reconcileRemoteCancellation(callId);
    }
  }

  Future<List<String>> getActiveCallIds() {
    return _platform.getActiveCallIds();
  }

  Future<bool> requestNotificationPermission() {
    return _platform.requestNotificationPermission();
  }

  Future<void> requestFullScreenIntentPermission() {
    return _platform.requestFullScreenIntentPermission();
  }

  /// Returns whether the app can schedule exact alarms (Android 12+).
  /// On iOS, always returns true.
  Future<bool> canScheduleExactAlarms() {
    return _platform.canScheduleExactAlarms();
  }

  /// Opens system settings for exact alarm permission (Android 12+).
  /// No-op on iOS.
  Future<void> requestExactAlarmPermission() {
    return _platform.requestExactAlarmPermission();
  }

  /// Configures post-call behavior when the user ends a call via [endCall].
  ///
  /// Does not apply to timeout, decline, or [markMissed]. On Android,
  /// [PostCallBehavior.backgroundOnEnded] moves the app to background.
  /// On iOS, the setting is accepted but has no effect.
  Future<void> setPostCallBehavior(PostCallBehavior behavior) {
    return _platform.setPostCallBehavior(
      _dtoPostCallBehaviorFromPublic(behavior),
    );
  }

  void _onEngineEvent(CallEvent event) {
    switch (event.type) {
      case CallEventType.incoming:
        final session = _ensureSessionFromEvent(
          event: event,
          isOutgoing: false,
          initialState: CallSessionState.ringing,
        );
        if (_isOpenIncomingLaunchAction(event.extra)) {
          _sessionController.add(session);
        }
        unawaited(session.applyNativeEvent(event));
        return;
      case CallEventType.accepted:
        if (_isRestoredOngoingEvent(event.extra)) {
          final session = _ensureRestoredOngoingSession(
            event: event,
            isOutgoing: false,
          );
          unawaited(
            _beginRestoredOngoingSession(
              session,
              shouldAnnounceWhenReady: _isOpenOngoingLaunchAction(event.extra),
            ),
          );
          return;
        }
        final session = _ensureSessionFromEvent(
          event: event,
          isOutgoing: false,
          initialState: _acceptedInitialState(event.extra),
        );
        unawaited(
          _handleAcceptedEvent(
            session,
            event,
            shouldAnnounceWhenReady: _isOpenOngoingLaunchAction(event.extra),
          ),
        );
        return;
      case CallEventType.started:
        if (_isRestoredOngoingEvent(event.extra)) {
          final session = _ensureRestoredOngoingSession(
            event: event,
            isOutgoing: true,
          );
          unawaited(
            _beginRestoredOngoingSession(
              session,
              shouldAnnounceWhenReady: _isOpenOngoingLaunchAction(event.extra),
            ),
          );
          return;
        }
        final session = _ensureSessionFromEvent(
          event: event,
          isOutgoing: true,
          initialState: CallSessionState.connecting,
        );
        unawaited(session.applyNativeEvent(event));
        if (_isOpenOngoingLaunchAction(event.extra)) {
          _sessionController.add(session);
        }
        return;
      case CallEventType.declined:
      case CallEventType.timeout:
      case CallEventType.missed:
        _invalidateAcceptFlow(event.callId);
        final session = _sessions[event.callId];
        if (session != null) {
          _recordTerminalEventType(event);
          unawaited(session.applyNativeEvent(event));
        } else {
          _terminalEventTypesByCallId.remove(event.callId);
        }
        return;
      case CallEventType.ended:
        _invalidateAcceptFlow(event.callId);
        final endedSession = _sessions[event.callId];
        if (endedSession != null) {
          if (_isCallKitEndTransactionFailure(event)) {
            unawaited(endedSession.applyNativeEvent(event));
            return;
          }
          _recordTerminalEventType(event);
          unawaited(endedSession.applyNativeEvent(event));
        } else {
          _terminalEventTypesByCallId.remove(event.callId);
        }
        return;
      case CallEventType.callback:
        return;
    }
  }

  Future<void> _handleAcceptedEvent(
    CallSession session,
    CallEvent event, {
    bool shouldAnnounceWhenReady = false,
  }) async {
    final isConfirmed = _isConfirmedAcceptance(event.extra);
    if (isConfirmed) {
      _invalidateAcceptFlow(session.callId);
      await _beginConfirmedAcceptedSession(
        session,
        shouldAnnounceWhenReady: shouldAnnounceWhenReady,
      );
      return;
    }

    final handling = _incomingCallHandling;
    if (handling is RealtimeIncomingCallHandling) {
      _invalidateAcceptFlow(session.callId);
      await _beginConfirmedAcceptedSession(
        session,
        shouldAnnounceWhenReady: shouldAnnounceWhenReady,
        needsNativeConfirmation: true,
      );
      return;
    }

    if (_acceptValidationsInFlight.contains(session.callId)) {
      return;
    }

    final validator = (handling as ValidatedIncomingCallHandling).validator;
    final flowVersion = _nextAcceptFlowVersion(session.callId);
    _acceptValidationsInFlight.add(session.callId);
    session.reportValidating();

    try {
      final decision = await validator(session);
      _acceptValidationsInFlight.remove(session.callId);
      if (!_isCurrentAcceptFlow(session.callId, flowVersion) ||
          session.isEnded) {
        return;
      }

      if (decision.extra != null && decision.extra!.isNotEmpty) {
        session.updateCallData(
          session.callData.copyWith(
            extra: _mergeExtraMaps(session.callData.extra, decision.extra),
          ),
        );
      }

      if (decision.isAllowed) {
        await _beginConfirmedAcceptedSession(
          session,
          shouldAnnounceWhenReady: shouldAnnounceWhenReady,
          needsNativeConfirmation: true,
        );
        return;
      }

      await _markMissedSafely(
        session,
        extra: _validationRejectExtra(
          session: session,
          decision: decision,
        ),
      );
    } catch (error, stackTrace) {
      _acceptValidationsInFlight.remove(session.callId);
      if (!_isCurrentAcceptFlow(session.callId, flowVersion) ||
          session.isEnded) {
        return;
      }
      Zone.current.handleUncaughtError(error, stackTrace);
      await _markMissedSafely(
        session,
        extra: _validationRejectExtra(
          session: session,
          decision: const CallAcceptDecision.reject(
            reason: CallAcceptRejectReason.failed,
          ),
        ),
      );
    }
  }

  Future<void> _beginConfirmedAcceptedSession(
    CallSession session, {
    required bool shouldAnnounceWhenReady,
    bool needsNativeConfirmation = false,
  }) async {
    if (needsNativeConfirmation) {
      try {
        await confirmAcceptedCall(session.callId);
      } catch (error, stackTrace) {
        Zone.current.handleUncaughtError(error, stackTrace);
        if (!session.isEnded) {
          await _markMissedSafely(
            session,
            extra: _validationRejectExtra(
              session: session,
              decision: const CallAcceptDecision.reject(
                reason: CallAcceptRejectReason.unavailable,
              ),
            ),
          );
        }
        return;
      }
    }

    if (session.isEnded) {
      return;
    }
    final wasValidating = session.state == CallSessionState.validating;
    final beginAnsweringFuture = session.beginAnswering();
    if (shouldAnnounceWhenReady || wasValidating) {
      _announcedRoutableSessions.add(session.callId);
      _sessionController.add(session);
    }
    unawaited(beginAnsweringFuture);
  }

  Future<void> _beginRestoredOngoingSession(
    CallSession session, {
    bool shouldAnnounceWhenReady = false,
  }) async {
    final beginResumeFuture = session.beginResume();
    if (shouldAnnounceWhenReady) {
      _announcedRoutableSessions.add(session.callId);
      _sessionController.add(session);
    }
    unawaited(beginResumeFuture);
  }

  void _onEngineEventStreamError(Object error, StackTrace stackTrace) {
    Zone.current.handleUncaughtError(error, stackTrace);
  }

  Future<void> _markMissedSafely(
    CallSession session, {
    Map<String, dynamic>? extra,
  }) async {
    // Remote cancellation owns notification submission and its ended event.
    // Do not turn a late validation rejection into a second missed-call flow.
    if (await _closeSessionIfRemotelyCancelled(session.callId) ||
        session.isEnded) {
      return;
    }
    try {
      await markMissed(session.callId, extra: extra);
    } catch (error, stackTrace) {
      Zone.current.handleUncaughtError(error, stackTrace);
      await Future<void>.delayed(Duration.zero);
      if (!session.isEnded) {
        session.reportEnded();
      }
    }
  }

  bool _hasConnected(CallSession session) {
    return session.connectedAt != null ||
        session.state == CallSessionState.connected ||
        session.state == CallSessionState.reconnecting;
  }

  bool _isConnectedSession(String callId) {
    final session = _sessions[callId];
    return session != null && !session.isEnded && _hasConnected(session);
  }

  /// Ends the pre-connect session for [callId] when native records it as
  /// remotely cancelled. Returns whether a session was closed.
  Future<bool> _closeSessionIfRemotelyCancelled(String callId) async {
    final session = _sessions[callId];
    if (session == null || session.isEnded || _hasConnected(session)) {
      return false;
    }
    final cancelled = await _platform.isCallRemotelyCancelled(callId);
    // The session may have ended, connected, or been replaced meanwhile.
    if (!cancelled ||
        !identical(_sessions[callId], session) ||
        session.isEnded ||
        _hasConnected(session)) {
      return false;
    }
    _invalidateAcceptFlow(callId);
    final event = CallEvent(
      callId: callId,
      type: CallEventType.ended,
      timestamp: DateTime.now(),
      extra: _mergeExtraMaps(session.callData.extra, <String, dynamic>{
        CallEventExtraKeys.outcomeReason:
            CallEventExtraKeys.outcomeReasonRemoteCancelled,
      }),
    );
    _recordTerminalEventType(event);
    await session.applyNativeEvent(event);
    return true;
  }

  void _onSessionChanged(String callId) {
    final session = _sessions[callId];
    if (session == null) {
      return;
    }
    if (session.isEnded) {
      _invalidateAcceptFlow(callId);
      _announcedRoutableSessions.remove(callId);
      _syncedConnectedAtMsByCallId.remove(callId);
      if (_shouldClearNativeCallStateOnSessionEnd(callId)) {
        unawaited(_clearNativeCallState(callId));
      }
      // Terminal states are absorbing; schedule cleanup once.
      if (_sessionCleanupTimers.containsKey(callId)) {
        return;
      }
      _sessionCleanupTimers[callId] = Timer(
        _sessionCleanupDelay,
        () => _disposeSession(callId),
      );
      return;
    }
    if (session.state == CallSessionState.connected) {
      final connectedAt = session.connectedAt;
      if (connectedAt != null) {
        final connectedAtMs = connectedAt.millisecondsSinceEpoch;
        if (_syncedConnectedAtMsByCallId[callId] != connectedAtMs) {
          _syncedConnectedAtMsByCallId[callId] = connectedAtMs;
          unawaited(
            _platform.syncCallConnectedState(
              callId,
              connectedAtMs: connectedAtMs,
            ),
          );
        }
      }
    }
    if (session.state != CallSessionState.connected &&
        session.state != CallSessionState.reconnecting) {
      _syncedConnectedAtMsByCallId.remove(callId);
    }
    if (_isRoutableSessionState(session.state)) {
      if (_announcedRoutableSessions.add(callId)) {
        _sessionController.add(session);
      }
    } else {
      _announcedRoutableSessions.remove(callId);
    }
    _sessionCleanupTimers.remove(callId)?.cancel();
  }

  Future<void> _clearNativeCallState(String callId) async {
    try {
      await _platform.clearCallState(callId);
    } catch (error, stackTrace) {
      Zone.current.handleUncaughtError(error, stackTrace);
    }
  }

  void _disposeSession(String callId) {
    _sessionCleanupTimers.remove(callId)?.cancel();
    _invalidateAcceptFlow(callId);
    _terminalEventTypesByCallId.remove(callId);
    _announcedRoutableSessions.remove(callId);
    _syncedConnectedAtMsByCallId.remove(callId);
    final session = _sessions.remove(callId);
    final listener = _sessionListeners.remove(callId);
    if (session == null || listener == null) {
      return;
    }
    session
      ..removeListener(listener)
      ..dispose();
  }

  void _disposeAllSessions() {
    for (final timer in _sessionCleanupTimers.values) {
      timer.cancel();
    }
    _sessionCleanupTimers.clear();
    _syncedConnectedAtMsByCallId.clear();
    _acceptFlowVersions.clear();
    _terminalEventTypesByCallId.clear();
    _acceptValidationsInFlight.clear();
    _announcedRoutableSessions.clear();

    final sessions = _sessions.values.toList(growable: false);
    for (final session in sessions) {
      final callId = session.callId;
      final listener = _sessionListeners.remove(callId);
      if (listener != null) {
        session.removeListener(listener);
      }
      session.dispose();
    }
    _sessions.clear();
  }

  CallSession _ensureSessionFromEvent({
    required CallEvent event,
    required bool isOutgoing,
    required CallSessionState initialState,
  }) {
    final existing = _sessions[event.callId];
    final callData = _callDataFromEvent(
      event,
      fallback: existing?.isEnded == false ? existing?.callData : null,
    );
    if (existing != null) {
      if (existing.isEnded) {
        _disposeSession(event.callId);
      } else {
        existing.updateCallData(callData);
        _reconcileSessionState(existing, initialState);
        return existing;
      }
    }
    return createSession(
      callData: callData,
      isOutgoing: isOutgoing,
      initialState: initialState,
    );
  }

  CallSession _ensureRestoredOngoingSession({
    required CallEvent event,
    required bool isOutgoing,
  }) {
    final connectedAt = _restoredConnectedAtFromExtra(event.extra);
    final existing = _sessions[event.callId];
    final callData = _callDataFromEvent(
      event,
      fallback: existing?.isEnded == false ? existing?.callData : null,
    );
    return createSession(
      callData: callData,
      isOutgoing: isOutgoing,
      initialState: _restoredOngoingInitialState(),
      initialConnectedAt: connectedAt,
    );
  }

  void _reconcileSessionState(CallSession session, CallSessionState target) {
    if (session.isEnded) {
      return;
    }
    switch (target) {
      case CallSessionState.idle:
        return;
      case CallSessionState.ringing:
        if (session.state == CallSessionState.idle) {
          session.reportRinging();
        }
        return;
      case CallSessionState.validating:
        if (session.state == CallSessionState.idle ||
            session.state == CallSessionState.ringing) {
          session.reportValidating();
        }
        return;
      case CallSessionState.connecting:
        if (session.state == CallSessionState.idle ||
            session.state == CallSessionState.ringing ||
            session.state == CallSessionState.validating) {
          session.reportConnecting();
        }
        return;
      case CallSessionState.connected:
        session.reportConnected();
        return;
      case CallSessionState.reconnecting:
        if (session.state == CallSessionState.connected ||
            session.state == CallSessionState.connecting) {
          session.reportReconnecting();
        }
        return;
      case CallSessionState.ended:
        session.reportEnded();
        return;
      case CallSessionState.failed:
        session.reportFailed();
        return;
    }
  }

  CallSession? _selectStartupRouteSession(List<CallSession> sessions) {
    CallSession? selected;
    var selectedPriority = -1;
    for (final session in sessions) {
      final priority = _startupRoutePriority(session);
      if (priority > selectedPriority) {
        selected = session;
        selectedPriority = priority;
      }
    }
    return selected;
  }

  int _startupRoutePriority(CallSession session) {
    if (_isExplicitIncomingStartupOpen(session)) {
      return 5;
    }
    final state = session.state;
    switch (state) {
      case CallSessionState.connected:
        return 4;
      case CallSessionState.reconnecting:
        return 3;
      case CallSessionState.connecting:
        return 2;
      case CallSessionState.validating:
      case CallSessionState.ringing:
      case CallSessionState.idle:
      case CallSessionState.ended:
      case CallSessionState.failed:
        return 1;
    }
  }

  bool _shouldOpenStartupSession(CallSession session) {
    if (_isExplicitIncomingStartupOpen(session)) {
      return true;
    }
    final state = session.state;
    return state == CallSessionState.connecting ||
        state == CallSessionState.connected ||
        state == CallSessionState.reconnecting;
  }

  bool _isRoutableSessionState(CallSessionState state) {
    return state != CallSessionState.validating &&
        state != CallSessionState.ended &&
        state != CallSessionState.failed;
  }

  CallSessionState _acceptedInitialState(Map<String, dynamic>? extra) {
    if (_isRestoredOngoingEvent(extra)) {
      return _restoredOngoingInitialState();
    }
    if (_isConfirmedAcceptance(extra) ||
        _incomingCallHandling is RealtimeIncomingCallHandling) {
      return CallSessionState.connecting;
    }
    return CallSessionState.validating;
  }

  CallSessionState _restoredOngoingInitialState() {
    return CallSessionState.reconnecting;
  }

  bool _isConfirmedAcceptance(Map<String, dynamic>? extra) {
    return extra?[CallEventExtraKeys.acceptanceState] ==
        CallEventExtraKeys.acceptanceStateConfirmed;
  }

  bool _isRestoredOngoingEvent(Map<String, dynamic>? extra) {
    return _restoredConnectedAtFromExtra(extra) != null;
  }

  DateTime? _restoredConnectedAtFromExtra(Map<String, dynamic>? extra) {
    final raw = extra?[CallEventExtraKeys.connectedAtMs];
    if (raw is! num) {
      return null;
    }
    final timestampMs = raw.toInt();
    if (timestampMs <= 0) {
      return null;
    }
    return DateTime.fromMillisecondsSinceEpoch(timestampMs);
  }

  int _nextAcceptFlowVersion(String callId) {
    final nextVersion = (_acceptFlowVersions[callId] ?? 0) + 1;
    _acceptFlowVersions[callId] = nextVersion;
    return nextVersion;
  }

  void _recordTerminalEventType(CallEvent event) {
    _terminalEventTypesByCallId[event.callId] = event.type;
  }

  /// iOS: [CallEventExtraKeys.outcomeReasonCallkitEndFailed] means native UUID
  /// mapping must stay so [endCall] can be retried; session must not go terminal.
  bool _isCallKitEndTransactionFailure(CallEvent event) {
    return event.type == CallEventType.ended &&
        event.extra?[CallEventExtraKeys.outcomeReason] ==
            CallEventExtraKeys.outcomeReasonCallkitEndFailed;
  }

  /// Preserve native notifications for missed, timeout and remote cancellation.
  bool _shouldClearNativeCallStateOnSessionEnd(String callId) {
    if (_sessions[callId]?.isRemotelyCancelled == true) {
      return false;
    }
    final terminalEventType = _terminalEventTypesByCallId[callId];
    return terminalEventType != CallEventType.missed &&
        terminalEventType != CallEventType.timeout;
  }

  void _invalidateAcceptFlow(String callId) {
    _acceptFlowVersions[callId] = (_acceptFlowVersions[callId] ?? 0) + 1;
    _acceptValidationsInFlight.remove(callId);
  }

  bool _isCurrentAcceptFlow(String callId, int version) {
    return _acceptFlowVersions[callId] == version;
  }

  Map<String, dynamic> _validationRejectExtra({
    required CallSession session,
    required CallAcceptDecision decision,
  }) {
    return _mergeExtraMaps(
      session.callData.extra,
      <String, dynamic>{
        CallEventExtraKeys.outcomeReason:
            (decision.reason ?? CallAcceptRejectReason.unknown).name,
        if (decision.extra != null) ...decision.extra!,
      },
    );
  }

  Map<String, dynamic> _mergeExtraMaps(
    Map<String, dynamic>? base,
    Map<String, dynamic>? extra,
  ) {
    final merged = <String, dynamic>{};
    if (base != null) {
      merged.addAll(base);
    }
    if (extra != null) {
      merged.addAll(extra);
    }
    return merged;
  }

  CallData _callDataFromEvent(CallEvent event, {required CallData? fallback}) {
    final fallbackData = fallback ?? _fallbackCallData(event.callId);
    // A raw outgoing start can create its session only after the native event.
    // Hydrate its options then; existing sessions keep their attempt settings.
    final outgoingOptions =
        fallback == null && event.type == CallEventType.started
        ? event.extra
        : null;
    final playRingback = outgoingOptions?['playRingback'];
    final maxRingbackSeconds = outgoingOptions?['maxRingbackSeconds'];
    final callerName =
        _readNonEmptyString(event.extra, 'callerName') ??
        fallbackData.callerName;
    final handle =
        _readNonEmptyString(event.extra, 'handle') ?? fallbackData.handle;
    final avatarUrl =
        _readString(event.extra, 'avatarUrl') ?? fallbackData.avatarUrl;
    final callType =
        _readCallType(event.extra?['callType']) ?? fallbackData.callType;

    return CallData(
      callId: event.callId,
      callerName: callerName,
      handle: handle,
      avatarUrl: avatarUrl,
      timeout: fallbackData.timeout,
      playRingback: playRingback is bool
          ? playRingback
          : fallbackData.playRingback,
      ringbackStartMode: RingbackStartMode.fromWireValue(
        _readString(outgoingOptions, 'ringbackStartMode') ??
            fallbackData.ringbackStartMode.wireValue,
      ),
      maxRingbackDuration: maxRingbackSeconds is int && maxRingbackSeconds > 0
          ? Duration(seconds: maxRingbackSeconds)
          : fallbackData.maxRingbackDuration,
      callType: callType,
      extra: event.extra ?? fallbackData.extra,
    );
  }

  CallData _fallbackCallData(String callId) {
    return CallData(
      callId: callId,
      callerName: 'Unknown',
      handle: '',
      callType: CallType.audio,
      extra: const <String, dynamic>{},
    );
  }

  void _requireEngineConfigured() {
    if (_engine != null) {
      return;
    }
    throw StateError(
      'CallwaveEngine is not set. Call setEngine(...) or configure(...) before session operations.',
    );
  }

  String? _readNonEmptyString(Map<String, dynamic>? map, String key) {
    final value = map?[key];
    if (value is! String) {
      return null;
    }
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  String? _readString(Map<String, dynamic>? map, String key) {
    final value = map?[key];
    return value is String ? value : null;
  }

  CallType? _readCallType(Object? raw) {
    if (raw is! String) {
      return null;
    }
    for (final callType in CallType.values) {
      if (callType.name == raw) {
        return callType;
      }
    }
    return null;
  }

  /// True when [extra] contains [CallEventExtraKeys.launchAction] set to
  /// [CallEventExtraKeys.launchActionOpenOngoing] (user tapped ongoing notification).
  bool _isOpenOngoingLaunchAction(Map<String, dynamic>? extra) {
    return extra?[CallEventExtraKeys.launchAction] ==
        CallEventExtraKeys.launchActionOpenOngoing;
  }

  bool _isOpenIncomingLaunchAction(Map<String, dynamic>? extra) {
    return extra?[CallEventExtraKeys.launchAction] ==
        CallEventExtraKeys.launchActionOpenIncoming;
  }

  bool _isExplicitIncomingStartupOpen(CallSession session) {
    return session.state == CallSessionState.ringing &&
        _isOpenIncomingLaunchAction(session.callData.extra);
  }

  Future<CallStartupAction?> _takePendingStartupAction() async {
    final dto = await _platform.takePendingStartupAction();
    if (dto == null) {
      return null;
    }
    return CallStartupAction(
      type: _startupActionTypeFromDto(dto.type),
      callId: dto.callId,
      callerName: dto.callerName,
      handle: dto.handle,
      avatarUrl: dto.avatarUrl,
      callType: _callTypeFromDto(dto.callType),
      extra: dto.extra,
    );
  }

  CallStartupActionType _startupActionTypeFromDto(
    platform.CallStartupActionType type,
  ) {
    switch (type) {
      case platform.CallStartupActionType.openMissedCall:
        return CallStartupActionType.openMissedCall;
      case platform.CallStartupActionType.callback:
        return CallStartupActionType.callback;
    }
  }

  platform.CallDataDto _toDto(CallData data) {
    return _toDtoWithStrategy(
      data,
      incomingAcceptStrategy: platform.IncomingAcceptStrategy.openImmediately,
    );
  }

  platform.CallDataDto _toDtoWithStrategy(
    CallData data, {
    required platform.IncomingAcceptStrategy incomingAcceptStrategy,
  }) {
    final backgroundValidatorHandles =
        _backgroundIncomingCallValidatorHandlesOrNull();
    return platform.CallDataDto(
      callId: data.callId,
      callerName: data.callerName,
      handle: data.handle,
      avatarUrl: data.avatarUrl,
      timeoutSeconds: data.timeout.inSeconds,
      callType: _dtoCallTypeFromPublic(data.callType),
      extra: data.extra,
      incomingAcceptStrategy: incomingAcceptStrategy,
      backgroundDispatcherHandle:
          backgroundValidatorHandles?.backgroundDispatcherHandle,
      backgroundCallbackHandle:
          backgroundValidatorHandles?.backgroundAcceptCallbackHandle,
      backgroundDeclineCallbackHandle:
          backgroundValidatorHandles?.backgroundDeclineCallbackHandle,
      playRingback: data.playRingback,
      ringbackStartMode: platform.RingbackStartMode.fromWireValue(
        data.ringbackStartMode.name,
      ),
      maxRingbackSeconds: math.max(1, data.maxRingbackDuration.inSeconds),
    );
  }

  Future<void> _syncBackgroundIncomingCallValidatorRegistration() async {
    final handles = _backgroundIncomingCallValidatorHandlesOrNull();
    if (handles == null) {
      await _platform.clearBackgroundIncomingCallValidator();
      return;
    }

    await _platform.registerBackgroundIncomingCallValidator(
      backgroundDispatcherHandle: handles.backgroundDispatcherHandle,
      backgroundCallbackHandle: handles.backgroundAcceptCallbackHandle,
      backgroundDeclineCallbackHandle: handles.backgroundDeclineCallbackHandle,
    );
  }

  _BackgroundIncomingCallValidatorHandles?
      _backgroundIncomingCallValidatorHandlesOrNull() {
    final acceptValidator = _backgroundIncomingCallValidator;
    final declineValidator = _backgroundIncomingCallDeclineValidator;
    if (acceptValidator == null && declineValidator == null) {
      return null;
    }

    final dispatcherHandle = ui.PluginUtilities.getCallbackHandle(
      _backgroundIncomingCallDispatcher,
    );
    final acceptCallbackHandle = acceptValidator == null
        ? null
        : ui.PluginUtilities.getCallbackHandle(acceptValidator);
    final declineCallbackHandle = declineValidator == null
        ? null
        : ui.PluginUtilities.getCallbackHandle(declineValidator);
    if (dispatcherHandle == null ||
        (acceptValidator != null && acceptCallbackHandle == null) ||
        (declineValidator != null && declineCallbackHandle == null)) {
      throw ArgumentError(
        'Background incoming call validators must be top-level or static functions.',
      );
    }

    return _BackgroundIncomingCallValidatorHandles(
      backgroundDispatcherHandle: dispatcherHandle.toRawHandle(),
      backgroundAcceptCallbackHandle: acceptCallbackHandle?.toRawHandle(),
      backgroundDeclineCallbackHandle: declineCallbackHandle?.toRawHandle(),
    );
  }

  CallEventType _eventTypeFromDto(
    platform.CallEventType dtoType,
  ) {
    switch (dtoType) {
      case platform.CallEventType.incoming:
        return CallEventType.incoming;
      case platform.CallEventType.accepted:
        return CallEventType.accepted;
      case platform.CallEventType.declined:
        return CallEventType.declined;
      case platform.CallEventType.ended:
        return CallEventType.ended;
      case platform.CallEventType.timeout:
        return CallEventType.timeout;
      case platform.CallEventType.missed:
        return CallEventType.missed;
      case platform.CallEventType.callback:
        return CallEventType.callback;
      case platform.CallEventType.started:
        return CallEventType.started;
    }
  }

  platform.CallType _dtoCallTypeFromPublic(
    CallType callType,
  ) {
    switch (callType) {
      case CallType.audio:
        return platform.CallType.audio;
      case CallType.video:
        return platform.CallType.video;
    }
  }

  CallType _callTypeFromDto(
    platform.CallType callType,
  ) {
    switch (callType) {
      case platform.CallType.audio:
        return CallType.audio;
      case platform.CallType.video:
        return CallType.video;
    }
  }

  platform.PostCallBehavior _dtoPostCallBehaviorFromPublic(
    PostCallBehavior behavior,
  ) {
    switch (behavior) {
      case PostCallBehavior.stayOpen:
        return platform.PostCallBehavior.stayOpen;
      case PostCallBehavior.backgroundOnEnded:
        return platform.PostCallBehavior.backgroundOnEnded;
    }
  }
}

const MethodChannel _backgroundValidationChannel = MethodChannel(
  'callwave_flutter/background',
);
const String _backgroundValidationMethod = 'validateBackgroundIncomingCall';
const String _backgroundDeclineMethod = 'reportBackgroundIncomingCallDecline';
const String _backgroundDispatcherReadyMethod = 'backgroundDispatcherReady';
const String _backgroundCallbackHandleKey = 'backgroundCallbackHandle';
const String _backgroundCallDataKey = 'callData';
const String _backgroundIsAllowedKey = 'isAllowed';
const String _backgroundIsReportedKey = 'isReported';
const String _backgroundReasonKey = 'reason';
const String _backgroundExtraKey = 'extra';

@pragma('vm:entry-point')
Future<void> _backgroundIncomingCallDispatcher() async {
  WidgetsFlutterBinding.ensureInitialized();
  ui.DartPluginRegistrant.ensureInitialized();
  _backgroundValidationChannel.setMethodCallHandler((call) async {
    final arguments = call.arguments as Map<Object?, Object?>?;
    switch (call.method) {
      case _backgroundValidationMethod:
        return _handleBackgroundAcceptValidation(arguments);
      case _backgroundDeclineMethod:
        return _handleBackgroundDeclineReport(arguments);
      default:
        throw MissingPluginException(
          'Unsupported background validation method: ${call.method}',
        );
    }
  });
  await _backgroundValidationChannel.invokeMethod<void>(
    _backgroundDispatcherReadyMethod,
  );
}

final class _BackgroundIncomingCallValidatorHandles {
  const _BackgroundIncomingCallValidatorHandles({
    required this.backgroundDispatcherHandle,
    this.backgroundAcceptCallbackHandle,
    this.backgroundDeclineCallbackHandle,
  });

  final int backgroundDispatcherHandle;
  final int? backgroundAcceptCallbackHandle;
  final int? backgroundDeclineCallbackHandle;
}

Future<Map<String, dynamic>> _handleBackgroundAcceptValidation(
  Map<Object?, Object?>? arguments,
) async {
  final request = _backgroundRequestFromArguments(arguments);
  if (request == null) {
    return const <String, dynamic>{
      _backgroundIsAllowedKey: false,
      _backgroundReasonKey: 'unknown',
    };
  }

  final callback = _backgroundAcceptCallbackFromArguments(arguments);
  if (callback == null) {
    return const <String, dynamic>{
      _backgroundIsAllowedKey: false,
      _backgroundReasonKey: 'unknown',
    };
  }

  final decision = await callback(request);
  return <String, dynamic>{
    _backgroundIsAllowedKey: decision.isAllowed,
    _backgroundReasonKey: decision.reason?.name,
    _backgroundExtraKey: decision.extra,
  };
}

Future<Map<String, dynamic>> _handleBackgroundDeclineReport(
  Map<Object?, Object?>? arguments,
) async {
  final request = _backgroundRequestFromArguments(arguments);
  if (request == null) {
    return const <String, dynamic>{
      _backgroundIsReportedKey: false,
      _backgroundReasonKey: 'unknown',
    };
  }

  final callback = _backgroundDeclineCallbackFromArguments(arguments);
  if (callback == null) {
    return const <String, dynamic>{
      _backgroundIsReportedKey: false,
      _backgroundReasonKey: 'unknown',
    };
  }

  final decision = await callback(request);
  return <String, dynamic>{
    _backgroundIsReportedKey: decision.isReported,
    _backgroundReasonKey: decision.reason?.name,
    _backgroundExtraKey: decision.extra,
  };
}

BackgroundIncomingCallValidator? _backgroundAcceptCallbackFromArguments(
  Map<Object?, Object?>? arguments,
) {
  if (arguments == null) {
    return null;
  }

  final callbackHandleRaw = arguments[_backgroundCallbackHandleKey];
  if (callbackHandleRaw is! int) {
    return null;
  }

  final callback = ui.PluginUtilities.getCallbackFromHandle(
    ui.CallbackHandle.fromRawHandle(callbackHandleRaw),
  );
  if (callback is! BackgroundIncomingCallValidator) {
    return null;
  }
  return callback;
}

BackgroundIncomingCallDeclineValidator? _backgroundDeclineCallbackFromArguments(
  Map<Object?, Object?>? arguments,
) {
  if (arguments == null) {
    return null;
  }

  final callbackHandleRaw = arguments[_backgroundCallbackHandleKey];
  if (callbackHandleRaw is! int) {
    return null;
  }

  final callback = ui.PluginUtilities.getCallbackFromHandle(
    ui.CallbackHandle.fromRawHandle(callbackHandleRaw),
  );
  if (callback is! BackgroundIncomingCallDeclineValidator) {
    return null;
  }
  return callback;
}

BackgroundIncomingCallValidationRequest? _backgroundRequestFromArguments(
  Map<Object?, Object?>? arguments,
) {
  if (arguments == null) {
    return null;
  }

  final rawPayload = arguments[_backgroundCallDataKey];
  if (rawPayload is! Map) {
    return null;
  }

  final payload = rawPayload.map<String, dynamic>((key, value) {
    return MapEntry(key.toString(), value);
  });
  final dto = platform.PayloadCodec.callDataFromMap(payload);
  return BackgroundIncomingCallValidationRequest(
    callId: dto.callId,
    callerName: dto.callerName,
    handle: dto.handle,
    avatarUrl: dto.avatarUrl,
    callType: dto.callType == platform.CallType.video
        ? CallType.video
        : CallType.audio,
    extra: dto.extra,
  );
}
