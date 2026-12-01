import 'dart:async';

import 'package:callwave_flutter/callwave_flutter.dart';
import 'package:callwave_flutter_platform_interface/callwave_flutter_platform_interface.dart'
    as platform;
import 'package:flutter_test/flutter_test.dart';

void main() {
  late _FakePlatform fakePlatform;

  setUp(() {
    _backgroundDeclineValidatorInvocationCount = 0;
    fakePlatform = _FakePlatform();
    platform.CallwaveFlutterPlatform.instance = fakePlatform;
    CallwaveFlutter.instance.setEngine(_FakeEngine());
  });

  tearDown(() async {
    CallwaveFlutter.instance.setEngine(_FakeEngine());
    await fakePlatform.dispose();
  });

  for (final playRingback in [true, false]) {
    test(
      'raw outgoing start hydrates ringback options (enabled=$playRingback)',
      () async {
        fakePlatform.emitOutgoingStarted = true;
        final data = CallData(
          callId: 'raw-controlled',
          callerName: 'Ava',
          handle: '+1',
          playRingback: playRingback,
          ringbackStartMode: RingbackStartMode.appControlled,
          maxRingbackDuration: const Duration(seconds: 23),
        );
        await CallwaveFlutter.instance.showOutgoingCall(data);
        await Future<void>.delayed(Duration.zero);
        final session = CallwaveFlutter.instance.getSession(data.callId)!;
        expect(
          session.callData.ringbackStartMode,
          RingbackStartMode.appControlled,
        );
        expect(session.callData.playRingback, playRingback);
        expect(session.callData.maxRingbackDuration, data.maxRingbackDuration);
        session.setCallScreenVisible(true);
        expect(fakePlatform.readiness, isEmpty);
        await session.allowOutgoingRingback();
        await Future<void>.delayed(Duration.zero);
        expect(
          fakePlatform.permissions,
          playRingback ? ['raw-controlled|attempt-1'] : isEmpty,
        );
        expect(
          fakePlatform.readiness,
          playRingback ? ['raw-controlled|attempt-1'] : isEmpty,
        );
      },
    );
  }

  test(
    'raw replacement uses its own options while ended session awaits cleanup',
    () async {
      fakePlatform.emitOutgoingStarted = true;
      const data = CallData(
        callId: 'raw-replacement',
        callerName: 'Ava',
        handle: '+1',
        ringbackStartMode: RingbackStartMode.appControlled,
        maxRingbackDuration: Duration(seconds: 23),
      );
      await CallwaveFlutter.instance.showOutgoingCall(data);
      await Future<void>.delayed(Duration.zero);
      final old = CallwaveFlutter.instance.getSession(data.callId)!;
      old.reportEnded();
      await CallwaveFlutter.instance.showOutgoingCall(
        data.copyWith(
          ringbackStartMode: RingbackStartMode.automatic,
          maxRingbackDuration: const Duration(seconds: 17),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      final current = CallwaveFlutter.instance.getSession(data.callId)!;
      expect(identical(current, old), isFalse);
      expect(current.callData.ringbackStartMode, RingbackStartMode.automatic);
      expect(current.callData.maxRingbackDuration, const Duration(seconds: 17));
      current.setCallScreenVisible(true);
      await old.allowOutgoingRingback();
      expect(fakePlatform.permissions, isEmpty);
      expect(fakePlatform.readiness, ['raw-replacement|attempt-1']);
    },
  );

  test(
    'app-controlled model survives native updates and permission is attempt-bound',
    () async {
      const data = CallData(
        callId: 'permission-reuse',
        callerName: 'Ava',
        handle: '+1',
        ringbackStartMode: RingbackStartMode.appControlled,
        maxRingbackDuration: Duration(seconds: 23),
      );
      expect(
        data.copyWith(callerName: 'Bob').ringbackStartMode,
        RingbackStartMode.appControlled,
      );
      final old = CallwaveFlutter.instance.createSession(
        callData: data,
        isOutgoing: true,
      );
      fakePlatform.emit(
        platform.CallEventDto(
          callId: data.callId,
          type: platform.CallEventType.started,
          timestampMs: DateTime.now().millisecondsSinceEpoch,
          extra: {
            CallEventExtraKeys.outgoingRingbackRequestId: 'old',
            'ringbackStartMode': 'automatic',
            'playRingback': false,
            'maxRingbackSeconds': 1,
          },
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(old.callData.ringbackStartMode, RingbackStartMode.appControlled);
      expect(old.callData.maxRingbackDuration, const Duration(seconds: 23));
      expect(old.callData.playRingback, isTrue);
      old.setCallScreenVisible(true);
      expect(fakePlatform.readiness, isEmpty);
      old.reportEnded();
      final current = CallwaveFlutter.instance.createSession(
        callData: data,
        isOutgoing: true,
      );
      await current.applyNativeEvent(
        CallEvent(
          callId: data.callId,
          type: CallEventType.started,
          timestamp: DateTime.now(),
          extra: {CallEventExtraKeys.outgoingRingbackRequestId: 'current'},
        ),
      );
      await old.allowOutgoingRingback();
      old.setCallScreenVisible(true);
      expect(fakePlatform.permissions, isEmpty);
      current.setCallScreenVisible(true);
      await current.allowOutgoingRingback();
      await Future<void>.delayed(Duration.zero);
      expect(fakePlatform.permissions, ['permission-reuse|current']);
      expect(fakePlatform.readiness, ['permission-reuse|current']);
    },
  );

  test(
    'screen readiness stays bound to its session when a call ID is reused',
    () async {
      CallEvent started(String requestId) => CallEvent(
        callId: 'reused',
        type: CallEventType.started,
        timestamp: DateTime.now(),
        extra: {CallEventExtraKeys.outgoingRingbackRequestId: requestId},
      );
      const data = CallData(callId: 'reused', callerName: 'Ava', handle: '+1');
      final old = CallwaveFlutter.instance.createSession(
        callData: data,
        isOutgoing: true,
      );
      await old.applyNativeEvent(started('old-attempt'));
      old.reportEnded();
      final current = CallwaveFlutter.instance.createSession(
        callData: data,
        isOutgoing: true,
      );
      await current.applyNativeEvent(started('new-attempt'));
      old.setCallScreenVisible(true);
      expect(fakePlatform.readiness, isEmpty);
      current.setCallScreenVisible(true);
      expect(fakePlatform.readiness, ['reused|new-attempt']);
    },
  );

  test('raw-event screen readiness forwards the captured token', () async {
    await CallwaveFlutter.instance.reportOutgoingCallScreenVisible(
      'raw-call',
      requestId: 'raw-attempt',
    );
    expect(fakePlatform.readiness, ['raw-call|raw-attempt']);
  });

  test('showIncomingCall delegates to platform interface', () async {
    await CallwaveFlutter.instance.showIncomingCall(
      const CallData(callId: 'c1', callerName: 'Ava', handle: '+1'),
    );

    expect(fakePlatform.lastIncomingCallId, 'c1');
  });

  test('showOutgoingCall forwards ringback options to platform', () async {
    await CallwaveFlutter.instance.showOutgoingCall(
      const CallData(callId: 'o1', callerName: 'Bob', handle: '+2'),
    );
    expect(fakePlatform.lastOutgoingCallData?.playRingback, isTrue);
    expect(
      fakePlatform.lastOutgoingCallData?.ringbackStartMode,
      platform.RingbackStartMode.automatic,
    );
    expect(fakePlatform.lastOutgoingCallData?.maxRingbackSeconds, 120);

    await CallwaveFlutter.instance.showOutgoingCall(
      const CallData(
        callId: 'o2',
        callerName: 'Bob',
        handle: '+2',
        playRingback: false,
        ringbackStartMode: RingbackStartMode.appControlled,
        maxRingbackDuration: Duration(seconds: 45),
      ),
    );
    expect(fakePlatform.lastOutgoingCallData?.playRingback, isFalse);
    expect(
      fakePlatform.lastOutgoingCallData?.ringbackStartMode,
      platform.RingbackStartMode.appControlled,
    );
    expect(fakePlatform.lastOutgoingCallData?.maxRingbackSeconds, 45);

    await CallwaveFlutter.instance.showOutgoingCall(
      const CallData(
        callId: 'o3',
        callerName: 'Bob',
        handle: '+2',
        maxRingbackDuration: Duration(milliseconds: 300),
      ),
    );
    expect(fakePlatform.lastOutgoingCallData?.maxRingbackSeconds, 1);
  });

  test(
      'validated incoming call uses defer-open strategy and registers background callbacks',
      () async {
    CallwaveFlutter.instance.configure(
      CallwaveConfiguration(
        engine: _FakeEngine(),
        incomingCallHandling: IncomingCallHandling.validated(
          validator: (_) async => const CallAcceptDecision.allow(),
        ),
        backgroundIncomingCallValidator: _backgroundIncomingCallValidator,
        backgroundIncomingCallDeclineValidator:
            _backgroundIncomingCallDeclineValidator,
      ),
    );

    await CallwaveFlutter.instance.showIncomingCall(
      const CallData(callId: 'c-validated', callerName: 'Ava', handle: '+1'),
    );

    expect(
      fakePlatform.lastIncomingCallData?.incomingAcceptStrategy,
      platform.IncomingAcceptStrategy.deferOpenUntilConfirmed,
    );
    expect(fakePlatform.lastBackgroundDispatcherHandle, isNotNull);
    expect(fakePlatform.lastBackgroundCallbackHandle, isNotNull);
    expect(fakePlatform.lastBackgroundDeclineCallbackHandle, isNotNull);
  });

  test('configure reports invalid background validator registration errors',
      () async {
    final capturedErrors = <Object>[];

    await runZonedGuarded(() async {
      CallwaveFlutter.instance.configure(
        CallwaveConfiguration(
          engine: _FakeEngine(),
          backgroundIncomingCallValidator: (request) async {
            return const CallAcceptDecision.allow();
          },
        ),
      );
      await Future<void>.delayed(Duration.zero);
    }, (error, _) {
      capturedErrors.add(error);
    });

    expect(capturedErrors.single, isA<ArgumentError>());
  });

  test('events are mapped to public model', () async {
    final completer = Completer<CallEvent>();
    final sub = CallwaveFlutter.instance.events.listen(completer.complete);

    fakePlatform.emit(
      const platform.CallEventDto(
        callId: 'c1',
        type: platform.CallEventType.accepted,
        timestampMs: 5000,
      ),
    );

    final event = await completer.future;
    await sub.cancel();

    expect(event.callId, 'c1');
    expect(event.type, CallEventType.accepted);
    expect(event.timestamp, DateTime.fromMillisecondsSinceEpoch(5000));
  });

  test(
      'live decline keeps using engine hook without background decline callback',
      () async {
    final engine = _FakeEngine();
    final sessionFuture = CallwaveFlutter.instance.sessions.first;

    CallwaveFlutter.instance.configure(
      CallwaveConfiguration(
        engine: engine,
        backgroundIncomingCallDeclineValidator:
            _backgroundIncomingCallDeclineValidator,
      ),
    );

    fakePlatform.emit(
      platform.CallEventDto(
        callId: 'c-live-decline',
        type: platform.CallEventType.incoming,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
        extra: const <String, dynamic>{
          'callerName': 'Ava',
          'handle': '+1 555 0101',
        },
      ),
    );
    final session = await sessionFuture;
    await Future<void>.delayed(Duration.zero);

    fakePlatform.emit(
      platform.CallEventDto(
        callId: 'c-live-decline',
        type: platform.CallEventType.declined,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    await Future<void>.delayed(Duration.zero);

    expect(session.state, CallSessionState.ended);
    expect(engine.declineCount, 1);
    expect(_backgroundDeclineValidatorInvocationCount, 0);
  });

  test('setPostCallBehavior delegates to platform interface', () async {
    await CallwaveFlutter.instance.setPostCallBehavior(
      PostCallBehavior.backgroundOnEnded,
    );

    expect(
      fakePlatform.postCallBehavior,
      platform.PostCallBehavior.backgroundOnEnded,
    );
  });

  test('exact alarm helpers delegate to platform interface', () async {
    fakePlatform.canScheduleExactAlarmsResult = false;

    final canSchedule = await CallwaveFlutter.instance.canScheduleExactAlarms();
    await CallwaveFlutter.instance.requestExactAlarmPermission();

    expect(canSchedule, isFalse);
    expect(fakePlatform.requestExactAlarmPermissionCount, 1);
  });

  test('CallData.copyWith can clear nullable fields', () {
    const original = CallData(
      callId: 'c-clear',
      callerName: 'Ava',
      handle: '+1',
      avatarUrl: 'https://x.test/avatar.png',
      extra: <String, dynamic>{'room': 'blue'},
    );

    final updated = original.copyWith(
      avatarUrl: null,
      extra: null,
    );

    expect(updated.avatarUrl, isNull);
    expect(updated.extra, isNull);
  });

  test('engine mode creates session and invokes answer callback once',
      () async {
    final engine = _FakeEngine();
    final sessionFuture = CallwaveFlutter.instance.sessions.first;

    CallwaveFlutter.instance.setEngine(engine);
    fakePlatform.emit(
      platform.CallEventDto(
        callId: 'c-engine',
        type: platform.CallEventType.accepted,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
        extra: const <String, dynamic>{
          'callerName': 'Ava',
          'handle': '+1 555 0101',
        },
      ),
    );

    final session = await sessionFuture;
    await Future<void>.delayed(Duration.zero);

    expect(session.callId, 'c-engine');
    expect(session.state, CallSessionState.connecting);
    expect(engine.answerCount, 1);

    fakePlatform.emit(
      platform.CallEventDto(
        callId: 'c-engine',
        type: platform.CallEventType.accepted,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(engine.answerCount, 1);
  });

  test('validated handling keeps accepted session hidden until allowed',
      () async {
    final engine = _FakeEngine();
    final validationGate = Completer<CallAcceptDecision>();
    final sessionFuture = CallwaveFlutter.instance.sessions.first;

    CallwaveFlutter.instance.configure(
      CallwaveConfiguration(
        engine: engine,
        incomingCallHandling: IncomingCallHandling.validated(
          validator: (_) => validationGate.future,
        ),
      ),
    );
    fakePlatform.emit(
      platform.CallEventDto(
        callId: 'c-validated-allow',
        type: platform.CallEventType.accepted,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
        extra: const <String, dynamic>{
          'callerName': 'Ava',
          'handle': '+1 555 0101',
        },
      ),
    );

    final session = await sessionFuture;
    await Future<void>.delayed(Duration.zero);

    expect(session.state, CallSessionState.validating);
    expect(engine.answerCount, 0);
    expect(fakePlatform.confirmAcceptedCallCount, 0);

    validationGate.complete(const CallAcceptDecision.allow());
    await Future<void>.delayed(Duration.zero);

    expect(session.state, CallSessionState.connecting);
    expect(engine.answerCount, 1);
    expect(fakePlatform.confirmAcceptedCallCount, 1);
    expect(fakePlatform.lastConfirmedCallId, 'c-validated-allow');
  });

  test('validated rejection marks missed with an outcome reason', () async {
    final engine = _FakeEngine();
    final sessionFuture = CallwaveFlutter.instance.sessions.first;

    CallwaveFlutter.instance.configure(
      CallwaveConfiguration(
        engine: engine,
        incomingCallHandling: IncomingCallHandling.validated(
          validator: (_) async => const CallAcceptDecision.reject(
            reason: CallAcceptRejectReason.cancelled,
          ),
        ),
      ),
    );
    fakePlatform.emit(
      platform.CallEventDto(
        callId: 'c-validated-reject',
        type: platform.CallEventType.accepted,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
        extra: const <String, dynamic>{
          'callerName': 'Ava',
          'handle': '+1 555 0101',
        },
      ),
    );

    final session = await sessionFuture;
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    expect(session.state, CallSessionState.ended);
    expect(engine.answerCount, 0);
    expect(fakePlatform.lastMarkedMissedCallId, 'c-validated-reject');
    expect(fakePlatform.clearCallStateCount, 0);
    expect(
      fakePlatform.lastMarkedMissedExtra?[CallEventExtraKeys.outcomeReason],
      CallAcceptRejectReason.cancelled.name,
    );
  });

  test('missed terminal event keeps native missed state intact', () async {
    final session = CallwaveFlutter.instance.createSession(
      callData: const CallData(
        callId: 'c-explicit-missed',
        callerName: 'Ava',
        handle: '+1 555 0101',
      ),
      isOutgoing: false,
      initialState: CallSessionState.ringing,
    );

    fakePlatform.emit(
      platform.CallEventDto(
        callId: 'c-explicit-missed',
        type: platform.CallEventType.missed,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    await Future<void>.delayed(Duration.zero);

    expect(session.state, CallSessionState.ended);
    expect(fakePlatform.clearCallStateCount, 0);
    expect(fakePlatform.lastClearedCallId, isNull);
  });

  test('timeout terminal flow keeps native missed state intact', () async {
    final session = CallwaveFlutter.instance.createSession(
      callData: const CallData(
        callId: 'c-timeout-missed',
        callerName: 'Ava',
        handle: '+1 555 0101',
      ),
      isOutgoing: false,
      initialState: CallSessionState.ringing,
    );

    fakePlatform.emit(
      platform.CallEventDto(
        callId: 'c-timeout-missed',
        type: platform.CallEventType.timeout,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    fakePlatform.emit(
      platform.CallEventDto(
        callId: 'c-timeout-missed',
        type: platform.CallEventType.missed,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    expect(session.state, CallSessionState.ended);
    expect(fakePlatform.clearCallStateCount, 0);
    expect(fakePlatform.lastClearedCallId, isNull);
  });

  test('ended terminal event still clears native call state', () async {
    final sessionFuture = CallwaveFlutter.instance.sessions.first;

    fakePlatform.emit(
      platform.CallEventDto(
        callId: 'c-clear-on-ended',
        type: platform.CallEventType.accepted,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    final session = await sessionFuture;
    await Future<void>.delayed(Duration.zero);

    fakePlatform.emit(
      platform.CallEventDto(
        callId: 'c-clear-on-ended',
        type: platform.CallEventType.ended,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    await Future<void>.delayed(Duration.zero);

    expect(session.state, CallSessionState.ended);
    expect(fakePlatform.clearCallStateCount, 1);
    expect(fakePlatform.lastClearedCallId, 'c-clear-on-ended');
  });

  test(
    'ended with CallKit end failure keeps session and skips clearCallState',
    () async {
      final sessionFuture = CallwaveFlutter.instance.sessions.first;

      fakePlatform.emit(
        platform.CallEventDto(
          callId: 'c-callkit-end-fail',
          type: platform.CallEventType.accepted,
          timestampMs: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      final session = await sessionFuture;
      await Future<void>.delayed(Duration.zero);

      fakePlatform.emit(
        platform.CallEventDto(
          callId: 'c-callkit-end-fail',
          type: platform.CallEventType.ended,
          timestampMs: DateTime.now().millisecondsSinceEpoch,
          extra: <String, dynamic>{
            CallEventExtraKeys.outcomeReason:
                CallEventExtraKeys.outcomeReasonCallkitEndFailed,
            CallEventExtraKeys.nativeErrorDescription: 'rejected',
          },
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(session.state, isNot(CallSessionState.ended));
      expect(session.error, 'rejected');
      expect(fakePlatform.clearCallStateCount, 0);
      expect(fakePlatform.lastClearedCallId, isNull);
    },
  );

  test('declined terminal event still clears native call state', () async {
    final sessionFuture = CallwaveFlutter.instance.sessions.first;

    fakePlatform.emit(
      platform.CallEventDto(
        callId: 'c-clear-on-declined',
        type: platform.CallEventType.incoming,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    final session = await sessionFuture;
    await Future<void>.delayed(Duration.zero);

    fakePlatform.emit(
      platform.CallEventDto(
        callId: 'c-clear-on-declined',
        type: platform.CallEventType.declined,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    await Future<void>.delayed(Duration.zero);

    expect(session.state, CallSessionState.ended);
    expect(fakePlatform.clearCallStateCount, 1);
    expect(fakePlatform.lastClearedCallId, 'c-clear-on-declined');
  });

  test('validated rejection still ends locally when markMissed throws',
      () async {
    final engine = _FakeEngine();
    final capturedErrors = <Object>[];
    fakePlatform.markMissedError = StateError('mark missed failed');

    await runZonedGuarded(() async {
      final sessionFuture = CallwaveFlutter.instance.sessions.first;

      CallwaveFlutter.instance.configure(
        CallwaveConfiguration(
          engine: engine,
          incomingCallHandling: IncomingCallHandling.validated(
            validator: (_) async => const CallAcceptDecision.reject(
              reason: CallAcceptRejectReason.cancelled,
            ),
          ),
        ),
      );
      fakePlatform.emit(
        platform.CallEventDto(
          callId: 'c-validated-mark-missed-failure',
          type: platform.CallEventType.accepted,
          timestampMs: DateTime.now().millisecondsSinceEpoch,
        ),
      );

      final session = await sessionFuture;
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(session.state, CallSessionState.ended);
      expect(
        fakePlatform.lastMarkedMissedCallId,
        'c-validated-mark-missed-failure',
      );
      expect(fakePlatform.clearCallStateCount, 1);
    }, (error, _) {
      capturedErrors.add(error);
    });

    expect(capturedErrors, hasLength(1));
    expect(capturedErrors.single, isA<StateError>());
  });

  test(
      'validated rejection preserves native missed state if missed event arrives before markMissed error',
      () async {
    final capturedErrors = <Object>[];
    fakePlatform.markMissedEmitEventBeforeThrow = true;
    fakePlatform.markMissedError = StateError('mark missed failed after emit');

    await runZonedGuarded(() async {
      final sessionFuture = CallwaveFlutter.instance.sessions.first;

      CallwaveFlutter.instance.configure(
        CallwaveConfiguration(
          engine: _FakeEngine(),
          incomingCallHandling: IncomingCallHandling.validated(
            validator: (_) async => const CallAcceptDecision.reject(
              reason: CallAcceptRejectReason.cancelled,
            ),
          ),
        ),
      );
      fakePlatform.emit(
        platform.CallEventDto(
          callId: 'c-validated-mark-missed-after-emit',
          type: platform.CallEventType.accepted,
          timestampMs: DateTime.now().millisecondsSinceEpoch,
        ),
      );

      final session = await sessionFuture;
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(session.state, CallSessionState.ended);
      expect(fakePlatform.clearCallStateCount, 0);
      expect(fakePlatform.lastClearedCallId, isNull);
    }, (error, _) {
      capturedErrors.add(error);
    });

    expect(capturedErrors, hasLength(1));
    expect(capturedErrors.single, isA<StateError>());
  });

  test('confirmAcceptedCall failures are reported and call is marked missed',
      () async {
    final capturedErrors = <Object>[];
    fakePlatform.confirmAcceptedCallError = StateError('confirm failed');

    await runZonedGuarded(() async {
      final sessionFuture = CallwaveFlutter.instance.sessions.first;

      CallwaveFlutter.instance.configure(
        CallwaveConfiguration(
          engine: _FakeEngine(),
          incomingCallHandling: IncomingCallHandling.validated(
            validator: (_) async => const CallAcceptDecision.allow(),
          ),
        ),
      );
      fakePlatform.emit(
        platform.CallEventDto(
          callId: 'c-confirm-failure',
          type: platform.CallEventType.accepted,
          timestampMs: DateTime.now().millisecondsSinceEpoch,
        ),
      );

      final session = await sessionFuture;
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(session.state, CallSessionState.ended);
      expect(fakePlatform.lastMarkedMissedCallId, 'c-confirm-failure');
      expect(
        fakePlatform.lastMarkedMissedExtra?[CallEventExtraKeys.outcomeReason],
        CallAcceptRejectReason.unavailable.name,
      );
    }, (error, _) {
      capturedErrors.add(error);
    });

    expect(capturedErrors, hasLength(1));
    expect(capturedErrors.single, isA<StateError>());
  });

  test('open ongoing launch action re-emits existing session for routing',
      () async {
    const callId = 'c-open-ongoing';
    final existing = CallwaveFlutter.instance.createSession(
      callData: const CallData(
        callId: callId,
        callerName: 'Ava',
        handle: '+1 555 0101',
      ),
      isOutgoing: false,
      initialState: CallSessionState.connecting,
    );

    final routedSessionFuture = CallwaveFlutter.instance.sessions.first;
    fakePlatform.emit(
      platform.CallEventDto(
        callId: callId,
        type: platform.CallEventType.accepted,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
        extra: const <String, dynamic>{
          'launchAction':
              'com.callwave.flutter.methodchannel.ACTION_OPEN_ONGOING',
        },
      ),
    );

    final routedSession = await routedSessionFuture;
    expect(identical(routedSession, existing), isTrue);
  });

  test('open incoming launch action re-emits existing ringing session',
      () async {
    const callId = 'c-open-incoming';
    final existing = CallwaveFlutter.instance.createSession(
      callData: const CallData(
        callId: callId,
        callerName: 'Ava',
        handle: '+1 555 0101',
      ),
      isOutgoing: false,
      initialState: CallSessionState.ringing,
    );

    final routedSessionFuture = CallwaveFlutter.instance.sessions.first;
    fakePlatform.emit(
      platform.CallEventDto(
        callId: callId,
        type: platform.CallEventType.incoming,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
        extra: const <String, dynamic>{
          CallEventExtraKeys.launchAction:
              CallEventExtraKeys.launchActionOpenIncoming,
        },
      ),
    );

    final routedSession = await routedSessionFuture;
    expect(identical(routedSession, existing), isTrue);
    expect(routedSession.state, CallSessionState.ringing);
  });

  test('started launchAction re-emits existing outgoing session for routing',
      () async {
    const callId = 'c-open-ongoing-started';
    final engine = _FakeEngine();
    CallwaveFlutter.instance.setEngine(engine);

    final existing = CallwaveFlutter.instance.createSession(
      callData: const CallData(
        callId: callId,
        callerName: 'Milo',
        handle: '+1 555 0202',
      ),
      isOutgoing: true,
      initialState: CallSessionState.connecting,
    );

    final routedSessionFuture = CallwaveFlutter.instance.sessions.first;
    fakePlatform.emit(
      platform.CallEventDto(
        callId: callId,
        type: platform.CallEventType.started,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
        extra: const <String, dynamic>{
          'launchAction':
              'com.callwave.flutter.methodchannel.ACTION_OPEN_ONGOING',
        },
      ),
    );

    final routedSession = await routedSessionFuture;
    await Future<void>.delayed(Duration.zero);

    expect(identical(routedSession, existing), isTrue);
    expect(existing.state, CallSessionState.connecting);
    expect(engine.startCount, 1);
    expect(engine.answerCount, 0);
  });

  test('restoreActiveSessions creates connecting session without engine hooks',
      () async {
    final engine = _FakeEngine();
    fakePlatform.activeCallIds = <String>['c-restore'];

    CallwaveFlutter.instance.setEngine(engine);
    await CallwaveFlutter.instance.restoreActiveSessions();

    final session = CallwaveFlutter.instance.getSession('c-restore');
    expect(session, isNotNull);
    expect(session!.state, CallSessionState.connecting);
    expect(engine.answerCount, 0);
    expect(engine.startCount, 0);
    expect(fakePlatform.getActiveCallEventSnapshotsCalled, isTrue);
  });

  test('restoreActiveSessions replays native snapshots for accepted calls',
      () async {
    final engine = _FakeEngine();
    fakePlatform.activeCallIds = <String>['c-restore-accepted'];
    fakePlatform.activeCallSnapshots = <platform.CallEventDto>[
      platform.CallEventDto(
        callId: 'c-restore-accepted',
        type: platform.CallEventType.accepted,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
        extra: const <String, dynamic>{
          'callerName': 'Ava',
          'handle': '+1 555 0101',
        },
      ),
    ];

    CallwaveFlutter.instance.setEngine(engine);
    await CallwaveFlutter.instance.restoreActiveSessions();
    await Future<void>.delayed(Duration.zero);

    final session = CallwaveFlutter.instance.getSession('c-restore-accepted');
    expect(session, isNotNull);
    expect(session!.callData.callerName, 'Ava');
    expect(engine.answerCount, 1);
  });

  test('restoreActiveSessions keeps incoming session in ringing state',
      () async {
    final engine = _FakeEngine();
    fakePlatform.activeCallIds = <String>['c-restore-incoming'];
    fakePlatform.activeCallSnapshots = <platform.CallEventDto>[
      platform.CallEventDto(
        callId: 'c-restore-incoming',
        type: platform.CallEventType.incoming,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
        extra: const <String, dynamic>{
          'callerName': 'Ava',
          'handle': '+1 555 0101',
        },
      ),
    ];

    CallwaveFlutter.instance.setEngine(engine);
    await CallwaveFlutter.instance.restoreActiveSessions();
    await Future<void>.delayed(Duration.zero);

    final session = CallwaveFlutter.instance.getSession('c-restore-incoming');
    expect(session, isNotNull);
    expect(session!.state, CallSessionState.ringing);
    expect(engine.answerCount, 0);
  });

  test('restoreActiveSessions replays native snapshots for started calls',
      () async {
    final engine = _FakeEngine();
    fakePlatform.activeCallIds = <String>['c-restore-started'];
    fakePlatform.activeCallSnapshots = <platform.CallEventDto>[
      platform.CallEventDto(
        callId: 'c-restore-started',
        type: platform.CallEventType.started,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
        extra: const <String, dynamic>{
          'callerName': 'Milo',
          'handle': '+1 555 0202',
        },
      ),
    ];

    CallwaveFlutter.instance.setEngine(engine);
    await CallwaveFlutter.instance.restoreActiveSessions();
    await Future<void>.delayed(Duration.zero);

    final session = CallwaveFlutter.instance.getSession('c-restore-started');
    expect(session, isNotNull);
    expect(session!.callData.callerName, 'Milo');
    expect(session.isOutgoing, isTrue);
    expect(engine.startCount, 1);
    expect(engine.answerCount, 0);
  });

  test(
      'restoreActiveSessions resumes previously connected accepted call with preserved timer',
      () async {
    final engine = _FakeEngine();
    final connectedAt =
        DateTime.now().subtract(const Duration(minutes: 2, seconds: 5));
    fakePlatform.activeCallIds = <String>['c-restore-resume-accepted'];
    fakePlatform.activeCallSnapshots = <platform.CallEventDto>[
      platform.CallEventDto(
        callId: 'c-restore-resume-accepted',
        type: platform.CallEventType.accepted,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
        extra: <String, dynamic>{
          'callerName': 'Ava',
          'handle': '+1 555 0101',
          CallEventExtraKeys.acceptanceState:
              CallEventExtraKeys.acceptanceStateConfirmed,
          CallEventExtraKeys.connectedAtMs: connectedAt.millisecondsSinceEpoch,
        },
      ),
    ];

    CallwaveFlutter.instance.setEngine(engine);
    await CallwaveFlutter.instance.restoreActiveSessions();
    await Future<void>.delayed(Duration.zero);

    final session =
        CallwaveFlutter.instance.getSession('c-restore-resume-accepted');
    expect(session, isNotNull);
    expect(session!.state, CallSessionState.reconnecting);
    expect(session.connectedAt?.millisecondsSinceEpoch,
        connectedAt.millisecondsSinceEpoch);
    expect(session.elapsed, greaterThanOrEqualTo(const Duration(minutes: 2)));
    expect(engine.resumeCount, 1);
    expect(engine.answerCount, 0);
    expect(engine.startCount, 0);
  });

  test(
      'restoreActiveSessions resumes previously connected started call with preserved timer',
      () async {
    final engine = _FakeEngine();
    final connectedAt = DateTime.now().subtract(const Duration(seconds: 47));
    fakePlatform.activeCallIds = <String>['c-restore-resume-started'];
    fakePlatform.activeCallSnapshots = <platform.CallEventDto>[
      platform.CallEventDto(
        callId: 'c-restore-resume-started',
        type: platform.CallEventType.started,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
        extra: <String, dynamic>{
          'callerName': 'Milo',
          'handle': '+1 555 0202',
          CallEventExtraKeys.connectedAtMs: connectedAt.millisecondsSinceEpoch,
        },
      ),
    ];

    CallwaveFlutter.instance.setEngine(engine);
    await CallwaveFlutter.instance.restoreActiveSessions();
    await Future<void>.delayed(Duration.zero);

    final session =
        CallwaveFlutter.instance.getSession('c-restore-resume-started');
    expect(session, isNotNull);
    expect(session!.state, CallSessionState.reconnecting);
    expect(session.isOutgoing, isTrue);
    expect(session.connectedAt?.millisecondsSinceEpoch,
        connectedAt.millisecondsSinceEpoch);
    expect(session.elapsed, greaterThanOrEqualTo(const Duration(seconds: 47)));
    expect(engine.resumeCount, 1);
    expect(engine.answerCount, 0);
    expect(engine.startCount, 0);
  });

  test(
      'connected session syncs connectedAt once and clears native state on end',
      () async {
    final session = CallwaveFlutter.instance.createSession(
      callData: const CallData(
        callId: 'c-sync-connected',
        callerName: 'Ava',
        handle: '+1 555 0101',
      ),
      isOutgoing: false,
      initialState: CallSessionState.connecting,
    );

    session.reportConnected();
    await Future<void>.delayed(Duration.zero);

    expect(fakePlatform.lastSyncedConnectedCallId, 'c-sync-connected');
    expect(fakePlatform.lastSyncedConnectedAtMs, isNotNull);

    session.reportEnded();
    await Future<void>.delayed(Duration.zero);

    expect(fakePlatform.lastClearedCallId, 'c-sync-connected');
  });

  test('prepareStartupRouteDecision opens call route for accepted startup',
      () async {
    final engine = _FakeEngine();
    fakePlatform.activeCallIds = <String>['c-startup-accepted'];
    fakePlatform.activeCallSnapshots = <platform.CallEventDto>[
      platform.CallEventDto(
        callId: 'c-startup-accepted',
        type: platform.CallEventType.accepted,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
      ),
    ];

    CallwaveFlutter.instance.setEngine(engine);
    final decision =
        await CallwaveFlutter.instance.prepareStartupRouteDecision();

    expect(decision.shouldOpenCall, isTrue);
    expect(decision.callId, 'c-startup-accepted');
    expect(decision.sessionState, CallSessionState.connecting);
  });

  test('prepareStartupRouteDecision opens call route for started startup',
      () async {
    final engine = _FakeEngine();
    fakePlatform.activeCallIds = <String>['c-startup-started'];
    fakePlatform.activeCallSnapshots = <platform.CallEventDto>[
      platform.CallEventDto(
        callId: 'c-startup-started',
        type: platform.CallEventType.started,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
      ),
    ];

    CallwaveFlutter.instance.setEngine(engine);
    final decision =
        await CallwaveFlutter.instance.prepareStartupRouteDecision();

    expect(decision.shouldOpenCall, isTrue);
    expect(decision.callId, 'c-startup-started');
    expect(decision.sessionState, CallSessionState.connecting);
  });

  test('prepareStartupRouteDecision stays on home for ringing-only startup',
      () async {
    final engine = _FakeEngine();
    fakePlatform.activeCallIds = <String>['c-startup-ringing'];
    fakePlatform.activeCallSnapshots = <platform.CallEventDto>[
      platform.CallEventDto(
        callId: 'c-startup-ringing',
        type: platform.CallEventType.incoming,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
      ),
    ];

    CallwaveFlutter.instance.setEngine(engine);
    final decision =
        await CallwaveFlutter.instance.prepareStartupRouteDecision();

    expect(decision.shouldOpenCall, isFalse);
    expect(decision.callId, isNull);
    expect(decision.sessionState, isNull);
    expect(decision.pendingAction, isNull);
  });

  test(
      'prepareStartupRouteDecision opens for explicit incoming startup without auto-answer',
      () async {
    final engine = _FakeEngine();
    fakePlatform.activeCallIds = <String>['c-startup-open-incoming'];
    fakePlatform.activeCallSnapshots = <platform.CallEventDto>[
      platform.CallEventDto(
        callId: 'c-startup-open-incoming',
        type: platform.CallEventType.incoming,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
        extra: const <String, dynamic>{
          CallEventExtraKeys.launchAction:
              CallEventExtraKeys.launchActionOpenIncoming,
        },
      ),
    ];

    CallwaveFlutter.instance.setEngine(engine);
    final decision =
        await CallwaveFlutter.instance.prepareStartupRouteDecision();

    expect(decision.shouldOpenCall, isTrue);
    expect(decision.callId, 'c-startup-open-incoming');
    expect(decision.sessionState, CallSessionState.ringing);
    expect(engine.answerCount, 0);
  });

  test('prepareStartupRouteDecision stays home for validated rejected startup',
      () async {
    fakePlatform.activeCallIds = <String>['c-startup-validated-reject'];
    fakePlatform.activeCallSnapshots = <platform.CallEventDto>[
      platform.CallEventDto(
        callId: 'c-startup-validated-reject',
        type: platform.CallEventType.accepted,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
        extra: const <String, dynamic>{
          'callerName': 'Ava',
          'handle': '+1 555 0101',
        },
      ),
    ];

    CallwaveFlutter.instance.configure(
      CallwaveConfiguration(
        engine: _FakeEngine(),
        incomingCallHandling: IncomingCallHandling.validated(
          validator: (_) async => const CallAcceptDecision.reject(
            reason: CallAcceptRejectReason.cancelled,
          ),
        ),
      ),
    );
    final decision =
        await CallwaveFlutter.instance.prepareStartupRouteDecision();

    expect(decision.shouldOpenCall, isFalse);
    expect(fakePlatform.lastMarkedMissedCallId, 'c-startup-validated-reject');
  });

  test('prepareStartupRouteDecision opens for validated approved startup',
      () async {
    fakePlatform.activeCallIds = <String>['c-startup-validated-allow'];
    fakePlatform.activeCallSnapshots = <platform.CallEventDto>[
      platform.CallEventDto(
        callId: 'c-startup-validated-allow',
        type: platform.CallEventType.accepted,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
        extra: const <String, dynamic>{
          'callerName': 'Ava',
          'handle': '+1 555 0101',
        },
      ),
    ];

    CallwaveFlutter.instance.configure(
      CallwaveConfiguration(
        engine: _FakeEngine(),
        incomingCallHandling: IncomingCallHandling.validated(
          validator: (_) async => const CallAcceptDecision.allow(),
        ),
      ),
    );
    final decision =
        await CallwaveFlutter.instance.prepareStartupRouteDecision();

    expect(decision.shouldOpenCall, isTrue);
    expect(decision.callId, 'c-startup-validated-allow');
    expect(decision.sessionState, CallSessionState.connecting);
    expect(fakePlatform.lastConfirmedCallId, 'c-startup-validated-allow');
  });

  test('prepareStartupRouteDecision returns pending missed-call open action',
      () async {
    fakePlatform.pendingStartupAction = const platform.CallStartupActionDto(
      type: platform.CallStartupActionType.openMissedCall,
      callId: 'c-missed-open',
      callerName: 'Ava',
      handle: '+1 555 0101',
      extra: <String, dynamic>{'roomType': 'one-to-one'},
    );

    final decision =
        await CallwaveFlutter.instance.prepareStartupRouteDecision();

    expect(decision.shouldOpenCall, isFalse);
    expect(decision.callId, isNull);
    expect(decision.pendingAction, isNotNull);
    expect(
      decision.pendingAction!.type,
      CallStartupActionType.openMissedCall,
    );
    expect(decision.pendingAction!.callId, 'c-missed-open');
    expect(fakePlatform.takePendingStartupActionCount, 1);
  });

  test('prepareStartupRouteDecision returns pending callback action', () async {
    fakePlatform.pendingStartupAction = const platform.CallStartupActionDto(
      type: platform.CallStartupActionType.callback,
      callId: 'c-missed-callback',
      callerName: 'Ava',
      handle: '+1 555 0101',
      callType: platform.CallType.video,
      extra: <String, dynamic>{'roomType': 'conference'},
    );

    final decision =
        await CallwaveFlutter.instance.prepareStartupRouteDecision();

    expect(decision.shouldOpenCall, isFalse);
    expect(decision.pendingAction, isNotNull);
    expect(decision.pendingAction!.type, CallStartupActionType.callback);
    expect(decision.pendingAction!.callType, CallType.video);
    expect(
      decision.pendingAction!.extra,
      <String, dynamic>{'roomType': 'conference'},
    );
  });

  test('active startup session wins over pending missed-call action', () async {
    fakePlatform.activeCallIds = <String>['c-startup-accepted'];
    fakePlatform.activeCallSnapshots = <platform.CallEventDto>[
      platform.CallEventDto(
        callId: 'c-startup-accepted',
        type: platform.CallEventType.accepted,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
      ),
    ];
    fakePlatform.pendingStartupAction = const platform.CallStartupActionDto(
      type: platform.CallStartupActionType.callback,
      callId: 'c-missed-callback',
      callerName: 'Ava',
      handle: '+1 555 0101',
    );

    final decision =
        await CallwaveFlutter.instance.prepareStartupRouteDecision();

    expect(decision.shouldOpenCall, isTrue);
    expect(decision.callId, 'c-startup-accepted');
    expect(decision.pendingAction, isNull);
    expect(fakePlatform.pendingStartupAction, isNull);
  });

  test('validated accept does not reopen after terminal event wins the race',
      () async {
    final engine = _FakeEngine();
    final validationGate = Completer<CallAcceptDecision>();
    final sessionFuture = CallwaveFlutter.instance.sessions.first;

    CallwaveFlutter.instance.configure(
      CallwaveConfiguration(
        engine: engine,
        incomingCallHandling: IncomingCallHandling.validated(
          validator: (_) => validationGate.future,
        ),
      ),
    );
    fakePlatform.emit(
      platform.CallEventDto(
        callId: 'c-validation-race',
        type: platform.CallEventType.accepted,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
      ),
    );

    final session = await sessionFuture;
    await Future<void>.delayed(Duration.zero);
    expect(session.state, CallSessionState.validating);

    fakePlatform.emit(
      platform.CallEventDto(
        callId: 'c-validation-race',
        type: platform.CallEventType.ended,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    await Future<void>.delayed(Duration.zero);

    validationGate.complete(const CallAcceptDecision.allow());
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    expect(session.state, CallSessionState.ended);
    expect(engine.answerCount, 0);
    expect(fakePlatform.confirmAcceptedCallCount, 0);
  });

  test('started event replaces lingering ended session with a fresh one',
      () async {
    const callId = 'c-reuse-after-ended';
    final endedSession = CallwaveFlutter.instance.createSession(
      callData: const CallData(
        callId: callId,
        callerName: 'Ava',
        handle: '+1 555 0101',
      ),
      isOutgoing: false,
      initialState: CallSessionState.connecting,
    );
    endedSession.reportEnded();
    await Future<void>.delayed(Duration.zero);

    final sessionFuture = CallwaveFlutter.instance.sessions.first;
    fakePlatform.emit(
      platform.CallEventDto(
        callId: callId,
        type: platform.CallEventType.started,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
        extra: const <String, dynamic>{
          'callerName': 'Milo',
          'handle': '+1 555 0202',
        },
      ),
    );

    final routedSession = await sessionFuture;
    await Future<void>.delayed(Duration.zero);

    expect(identical(routedSession, endedSession), isFalse);
    expect(routedSession.isOutgoing, isTrue);
    expect(routedSession.state, CallSessionState.connecting);
    expect(routedSession.callData.callerName, 'Milo');
  });

  group('remote cancellation', () {
    Future<void> settle() async {
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
    }

    CallSession ringingSession(String callId, {CallSessionState? state}) {
      return CallwaveFlutter.instance.createSession(
        callData: CallData(callId: callId, callerName: 'Ava', handle: '+1'),
        isOutgoing: false,
        initialState: state ?? CallSessionState.ringing,
      );
    }

    test('closes a ringing call once with a remote_cancelled ended event',
        () async {
      final engine = _FakeEngine();
      CallwaveFlutter.instance.setEngine(engine);
      final endedReasons = <Object?>[];
      final subscription = CallwaveFlutter.instance.events
          .where((event) => event.type == CallEventType.ended)
          .listen((event) {
        endedReasons.add(event.extra?[CallEventExtraKeys.outcomeReason]);
      });
      fakePlatform.activeCallIds = <String>['rc-ringing'];
      final session = ringingSession('rc-ringing');

      final cancelled =
          await CallwaveFlutter.instance.cancelCallRemotely('rc-ringing');
      final repeated =
          await CallwaveFlutter.instance.cancelCallRemotely('rc-ringing');
      await settle();
      await subscription.cancel();

      expect(cancelled, isTrue);
      expect(repeated, isFalse);
      expect(session.state, CallSessionState.ended);
      expect(session.isRemotelyCancelled, isTrue);
      expect(engine.endCount, 1);
      expect(engine.lastEndWasRemotelyCancelled, isTrue);
      expect(endedReasons, <Object?>[
        CallEventExtraKeys.outcomeReasonRemoteCancelled,
      ]);
      expect(fakePlatform.lastMarkedMissedCallId, isNull);
      expect(fakePlatform.lastClearedCallId, isNull);
      expect(
        await CallwaveFlutter.instance.isCallRemotelyCancelled('rc-ringing'),
        isTrue,
      );
    });

    test('buffered remote ended events preserve notification state', () async {
      final engine = _FakeEngine();
      CallwaveFlutter.instance.setEngine(engine);
      final session = ringingSession('rc-buffered');
      final event = platform.CallEventDto(
        callId: session.callId,
        type: platform.CallEventType.ended,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
        extra: const <String, dynamic>{
          CallEventExtraKeys.outcomeReason:
              CallEventExtraKeys.outcomeReasonRemoteCancelled,
        },
      );
      fakePlatform.emit(event);
      await settle();
      // Duplicate delivery and a notification tap must not trigger cleanup.
      fakePlatform.emit(event);
      fakePlatform.emit(platform.CallEventDto(
        callId: session.callId,
        type: platform.CallEventType.missed,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
        extra: const <String, dynamic>{
          CallEventExtraKeys.launchAction:
              CallEventExtraKeys.launchActionOpenMissedCall,
        },
      ));
      await settle();
      expect(session.isEnded, isTrue);
      expect(session.isRemotelyCancelled, isTrue);
      expect(engine.endCount, 1);
      expect(engine.lastEndWasRemotelyCancelled, isTrue);
      expect(fakePlatform.lastClearedCallId, isNull);
      expect(fakePlatform.lastMarkedMissedCallId, isNull);
    });

    test('closes a connecting call', () async {
      fakePlatform.activeCallIds = <String>['rc-connecting'];
      final session = ringingSession(
        'rc-connecting',
        state: CallSessionState.connecting,
      );

      expect(
        await CallwaveFlutter.instance.cancelCallRemotely('rc-connecting'),
        isTrue,
      );
      await settle();

      expect(session.state, CallSessionState.ended);
      expect(session.isRemotelyCancelled, isTrue);
    });

    test('leaves a connected call alone and records nothing', () async {
      fakePlatform.activeCallIds = <String>['rc-connected'];
      final session = ringingSession(
        'rc-connected',
        state: CallSessionState.connected,
      );

      final cancelled =
          await CallwaveFlutter.instance.cancelCallRemotely('rc-connected');
      await settle();

      expect(cancelled, isFalse);
      expect(fakePlatform.cancelCallRemotelyCount, 0);
      expect(session.state, CallSessionState.connected);
      expect(session.isRemotelyCancelled, isFalse);
      expect(
        await CallwaveFlutter.instance.isCallRemotelyCancelled('rc-connected'),
        isFalse,
      );
    });

    test('records a cancellation that arrives before the incoming push',
        () async {
      final cancelled =
          await CallwaveFlutter.instance.cancelCallRemotely('rc-early');

      expect(cancelled, isFalse);
      expect(fakePlatform.remotelyCancelledCallIds, contains('rc-early'));
      expect(
        await CallwaveFlutter.instance.isCallRemotelyCancelled('rc-early'),
        isTrue,
      );
    });

    test('an older cancelled call does not affect a newer call', () async {
      await CallwaveFlutter.instance.cancelCallRemotely('rc-old');
      fakePlatform.activeCallIds = <String>['rc-new'];
      final session = ringingSession('rc-new');

      await CallwaveFlutter.instance.reconcileRemoteCancellations();
      await CallwaveFlutter.instance.cancelCallRemotely('rc-old');
      await settle();

      expect(session.state, CallSessionState.ringing);
      expect(
        await CallwaveFlutter.instance.reconcileRemoteCancellation('rc-new'),
        isFalse,
      );
    });

    test('reconcile closes a session cancelled from another isolate',
        () async {
      fakePlatform.activeCallIds = <String>['rc-other-isolate'];
      final session = ringingSession('rc-other-isolate');
      // Another isolate recorded the cancellation; its ended event never
      // reached this isolate.
      fakePlatform.remotelyCancelledCallIds.add('rc-other-isolate');
      fakePlatform.emitEndedOnRemoteCancel = false;

      final first = await CallwaveFlutter.instance.reconcileRemoteCancellation(
        'rc-other-isolate',
      );
      await settle();

      expect(first, isTrue);
      expect(session.state, CallSessionState.ended);
      expect(session.isRemotelyCancelled, isTrue);
      expect(fakePlatform.lastClearedCallId, isNull);
      expect(fakePlatform.lastMarkedMissedCallId, isNull);
    });

    test('reconcileRemoteCancellations applies to every current session',
        () async {
      fakePlatform.emitEndedOnRemoteCancel = false;
      final cancelledSession = ringingSession('rc-bulk-cancelled');
      fakePlatform.remotelyCancelledCallIds.add('rc-bulk-cancelled');

      await CallwaveFlutter.instance.reconcileRemoteCancellations();
      await settle();

      expect(cancelledSession.state, CallSessionState.ended);
      expect(cancelledSession.isRemotelyCancelled, isTrue);
    });

    test('a rejected validation preserves remote cancellation notification state',
        () async {
      final decision = Completer<CallAcceptDecision>();
      final sessionFuture = CallwaveFlutter.instance.sessions.first;
      CallwaveFlutter.instance.configure(
        CallwaveConfiguration(
          engine: _FakeEngine(),
          incomingCallHandling: IncomingCallHandling.validated(
            validator: (_) => decision.future,
          ),
        ),
      );
      fakePlatform.emit(
        platform.CallEventDto(
          callId: 'rc-validating',
          type: platform.CallEventType.accepted,
          timestampMs: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      final session = await sessionFuture;
      await settle();
      expect(session.state, CallSessionState.validating);

      // Recorded by another isolate while the validator is running.
      fakePlatform.remotelyCancelledCallIds.add('rc-validating');
      decision.complete(
        const CallAcceptDecision.reject(reason: CallAcceptRejectReason.failed),
      );
      await settle();

      expect(session.state, CallSessionState.ended);
      expect(session.isRemotelyCancelled, isTrue);
      expect(fakePlatform.lastMarkedMissedCallId, isNull);
    });

    test('cancellation during validation skips accept confirmation', () async {
      final decision = Completer<CallAcceptDecision>();
      final engine = _FakeEngine();
      final sessionFuture = CallwaveFlutter.instance.sessions.first;
      CallwaveFlutter.instance.configure(
        CallwaveConfiguration(
          engine: engine,
          incomingCallHandling: IncomingCallHandling.validated(
            validator: (_) => decision.future,
          ),
        ),
      );
      fakePlatform.activeCallIds = <String>['rc-validating-allow'];
      fakePlatform.emit(
        platform.CallEventDto(
          callId: 'rc-validating-allow',
          type: platform.CallEventType.accepted,
          timestampMs: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      final session = await sessionFuture;
      await settle();

      expect(
        await CallwaveFlutter.instance.cancelCallRemotely(
          'rc-validating-allow',
        ),
        isTrue,
      );
      decision.complete(const CallAcceptDecision.allow());
      await settle();

      expect(session.state, CallSessionState.ended);
      expect(session.isRemotelyCancelled, isTrue);
      expect(fakePlatform.confirmAcceptedCallCount, 0);
      expect(engine.answerCount, 0);
    });
  });
}

class _FakePlatform extends platform.CallwaveFlutterPlatform {
  final readiness = <String>[];
  final permissions = <String>[];

  @override
  Future<void> allowOutgoingRingback(
    String callId, {
    required String requestId,
  }) async {
    permissions.add('$callId|$requestId');
  }

  @override
  Future<void> reportOutgoingCallScreenVisible(
    String callId, {
    required String requestId,
  }) async {
    readiness.add('$callId|$requestId');
  }

  final StreamController<platform.CallEventDto> _controller =
      StreamController<platform.CallEventDto>.broadcast();

  List<String> activeCallIds = const <String>[];
  List<platform.CallEventDto> activeCallSnapshots =
      const <platform.CallEventDto>[];
  bool getActiveCallEventSnapshotsCalled = false;
  bool syncActiveCallsToEventsCalled = false;
  String? lastIncomingCallId;
  platform.CallDataDto? lastIncomingCallData;
  platform.CallDataDto? lastOutgoingCallData;
  bool emitOutgoingStarted = false;
  String? lastConfirmedCallId;
  String? lastMarkedMissedCallId;
  Map<String, dynamic>? lastMarkedMissedExtra;
  String? lastSyncedConnectedCallId;
  int? lastSyncedConnectedAtMs;
  String? lastClearedCallId;
  int clearCallStateCount = 0;
  int? lastBackgroundDispatcherHandle;
  int? lastBackgroundCallbackHandle;
  int? lastBackgroundDeclineCallbackHandle;
  Object? markMissedError;
  bool markMissedEmitEventBeforeThrow = false;
  Object? confirmAcceptedCallError;
  int confirmAcceptedCallCount = 0;
  int takePendingStartupActionCount = 0;
  platform.PostCallBehavior postCallBehavior =
      platform.PostCallBehavior.stayOpen;
  platform.CallStartupActionDto? pendingStartupAction;
  bool canScheduleExactAlarmsResult = true;
  int requestExactAlarmPermissionCount = 0;

  @override
  Stream<platform.CallEventDto> get events => _controller.stream;

  void emit(platform.CallEventDto event) {
    _controller.add(event);
  }

  Future<void> dispose() async {
    await _controller.close();
  }

  void _removeActiveCall(String callId) {
    activeCallIds = activeCallIds.where((id) => id != callId).toList();
    activeCallSnapshots = activeCallSnapshots
        .where((event) => event.callId != callId)
        .toList(growable: false);
  }

  @override
  Future<void> endCall(String callId) async {
    _removeActiveCall(callId);
  }

  /// Mirrors native semantics: records unless connected, closes when active.
  final Set<String> remotelyCancelledCallIds = <String>{};
  final Set<String> nativeConnectedCallIds = <String>{};
  int cancelCallRemotelyCount = 0;
  bool emitEndedOnRemoteCancel = true;

  @override
  Future<bool> cancelCallRemotely(String callId) async {
    cancelCallRemotelyCount += 1;
    if (nativeConnectedCallIds.contains(callId)) {
      return false;
    }
    remotelyCancelledCallIds.add(callId);
    if (!activeCallIds.contains(callId)) {
      return false;
    }
    _removeActiveCall(callId);
    if (emitEndedOnRemoteCancel) {
      emit(
        platform.CallEventDto(
          callId: callId,
          type: platform.CallEventType.ended,
          timestampMs: DateTime.now().millisecondsSinceEpoch,
          extra: const <String, dynamic>{
            CallEventExtraKeys.outcomeReason:
                CallEventExtraKeys.outcomeReasonRemoteCancelled,
          },
        ),
      );
    }
    return true;
  }

  @override
  Future<bool> isCallRemotelyCancelled(String callId) async {
    return remotelyCancelledCallIds.contains(callId);
  }

  @override
  Future<void> registerBackgroundIncomingCallValidator({
    required int backgroundDispatcherHandle,
    int? backgroundCallbackHandle,
    int? backgroundDeclineCallbackHandle,
  }) async {
    lastBackgroundDispatcherHandle = backgroundDispatcherHandle;
    lastBackgroundCallbackHandle = backgroundCallbackHandle;
    lastBackgroundDeclineCallbackHandle = backgroundDeclineCallbackHandle;
  }

  @override
  Future<void> clearBackgroundIncomingCallValidator() async {
    lastBackgroundDispatcherHandle = null;
    lastBackgroundCallbackHandle = null;
    lastBackgroundDeclineCallbackHandle = null;
  }

  @override
  Future<void> acceptCall(String callId) async {}

  @override
  Future<void> confirmAcceptedCall(String callId) async {
    confirmAcceptedCallCount += 1;
    lastConfirmedCallId = callId;
    final error = confirmAcceptedCallError;
    if (error != null) {
      throw error;
    }
  }

  @override
  Future<void> declineCall(String callId) async {
    _removeActiveCall(callId);
  }

  @override
  Future<void> syncCallConnectedState(
    String callId, {
    required int connectedAtMs,
  }) async {
    lastSyncedConnectedCallId = callId;
    lastSyncedConnectedAtMs = connectedAtMs;
  }

  @override
  Future<void> clearCallState(String callId) async {
    clearCallStateCount += 1;
    lastClearedCallId = callId;
    _removeActiveCall(callId);
  }

  @override
  Future<List<String>> getActiveCallIds() async => activeCallIds;

  @override
  Future<List<platform.CallEventDto>> getActiveCallEventSnapshots() async {
    getActiveCallEventSnapshotsCalled = true;
    return List<platform.CallEventDto>.of(activeCallSnapshots);
  }

  @override
  Future<void> syncActiveCallsToEvents() async {
    syncActiveCallsToEventsCalled = true;
    for (final event in activeCallSnapshots) {
      emit(event);
    }
  }

  @override
  Future<platform.CallStartupActionDto?> takePendingStartupAction() async {
    takePendingStartupActionCount += 1;
    final action = pendingStartupAction;
    pendingStartupAction = null;
    return action;
  }

  @override
  Future<void> initialize() async {}

  @override
  Future<void> markMissed(
    String callId, {
    Map<String, dynamic>? extra,
  }) async {
    _removeActiveCall(callId);
    lastMarkedMissedCallId = callId;
    lastMarkedMissedExtra = extra;
    if (markMissedEmitEventBeforeThrow) {
      emit(
        platform.CallEventDto(
          callId: callId,
          type: platform.CallEventType.missed,
          timestampMs: DateTime.now().millisecondsSinceEpoch,
          extra: extra,
        ),
      );
    }
    final error = markMissedError;
    if (error != null) {
      throw error;
    }
    emit(
      platform.CallEventDto(
        callId: callId,
        type: platform.CallEventType.missed,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
        extra: extra,
      ),
    );
  }

  @override
  Future<void> requestFullScreenIntentPermission() async {}

  @override
  Future<bool> canScheduleExactAlarms() async => canScheduleExactAlarmsResult;

  @override
  Future<void> requestExactAlarmPermission() async {
    requestExactAlarmPermissionCount += 1;
  }

  @override
  Future<bool> requestNotificationPermission() async => true;

  @override
  Future<void> setPostCallBehavior(platform.PostCallBehavior behavior) async {
    postCallBehavior = behavior;
  }

  @override
  Future<void> showIncomingCall(platform.CallDataDto data) async {
    lastIncomingCallId = data.callId;
    lastIncomingCallData = data;
  }

  @override
  Future<void> showOutgoingCall(platform.CallDataDto data) async {
    lastOutgoingCallData = data;
    if (emitOutgoingStarted) {
      emit(
        platform.CallEventDto(
          callId: data.callId,
          type: platform.CallEventType.started,
          timestampMs: DateTime.now().millisecondsSinceEpoch,
          extra: {
            'ringbackStartMode': data.ringbackStartMode.wireValue,
            'playRingback': data.playRingback,
            'maxRingbackSeconds': data.maxRingbackSeconds,
            if (data.playRingback)
              CallEventExtraKeys.outgoingRingbackRequestId: 'attempt-1',
          },
        ),
      );
    }
  }
}

class _FakeEngine extends CallwaveEngine {
  int answerCount = 0;
  int declineCount = 0;
  int startCount = 0;
  int resumeCount = 0;

  @override
  Future<void> onAnswerCall(CallSession session) async {
    answerCount += 1;
  }

  @override
  Future<void> onStartCall(CallSession session) async {
    startCount += 1;
  }

  @override
  Future<void> onResumeCall(CallSession session) async {
    resumeCount += 1;
  }

  int endCount = 0;
  bool? lastEndWasRemotelyCancelled;

  @override
  Future<void> onEndCall(CallSession session) async {
    endCount += 1;
    lastEndWasRemotelyCancelled = session.isRemotelyCancelled;
  }

  @override
  Future<void> onDeclineCall(CallSession session) async {
    declineCount += 1;
  }

  @override
  Future<void> onMuteChanged(CallSession session, bool muted) async {}

  @override
  Future<void> onSpeakerChanged(CallSession session, bool speakerOn) async {}

  @override
  Future<void> onCameraChanged(CallSession session, bool enabled) async {}

  @override
  Future<void> onCameraSwitch(CallSession session) async {}

  @override
  Future<void> onDispose(CallSession session) async {}
}

Future<CallAcceptDecision> _backgroundIncomingCallValidator(
  BackgroundIncomingCallValidationRequest request,
) async {
  return CallAcceptDecision.allow(
    extra: <String, dynamic>{
      'validatedCallId': request.callId,
    },
  );
}

int _backgroundDeclineValidatorInvocationCount = 0;

Future<CallDeclineDecision> _backgroundIncomingCallDeclineValidator(
  BackgroundIncomingCallValidationRequest request,
) async {
  _backgroundDeclineValidatorInvocationCount += 1;
  return CallDeclineDecision.reported(
    extra: <String, dynamic>{
      'reportedCallId': request.callId,
    },
  );
}
