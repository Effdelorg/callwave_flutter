import 'package:callwave_flutter_method_channel/callwave_flutter_method_channel.dart';
import 'package:callwave_flutter_platform_interface/callwave_flutter_platform_interface.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('screen readiness forwards the captured call attempt', () async {
    const channel = MethodChannel('callwave_flutter/methods');
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );
    final plugin = MethodChannelCallwaveFlutter();
    await plugin.reportOutgoingCallScreenVisible(
      'call',
      requestId: 'attempt-1',
    );
    expect(calls.map((call) => call.method), [
      'initialize',
      'reportOutgoingCallScreenVisible',
    ]);
    expect(calls.last.arguments, {'callId': 'call', 'requestId': 'attempt-1'});
    await plugin.allowOutgoingRingback('call', requestId: 'attempt-1');
    expect(calls.last.method, 'allowOutgoingRingback');
    expect(calls.last.arguments, {'callId': 'call', 'requestId': 'attempt-1'});
    await plugin.reportOutgoingCallScreenHidden('call', requestId: 'attempt-1');
    expect(calls.last.method, 'reportOutgoingCallScreenHidden');
    expect(calls.last.arguments, {'callId': 'call', 'requestId': 'attempt-1'});
  });

  test('registerWith sets platform instance', () {
    MethodChannelCallwaveFlutter.registerWith();
    expect(
        CallwaveFlutterPlatform.instance, isA<MethodChannelCallwaveFlutter>());
  });

  test('setPostCallBehavior sends method channel payload', () async {
    const channel = MethodChannel('callwave_flutter/methods');
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    final plugin = MethodChannelCallwaveFlutter();
    await plugin.setPostCallBehavior(PostCallBehavior.backgroundOnEnded);

    expect(calls.map((call) => call.method), <String>[
      'initialize',
      'setPostCallBehavior',
    ]);

    final args = calls.last.arguments as Map<dynamic, dynamic>;
    expect(args[PayloadCodec.keyPostCallBehavior], 'backgroundOnEnded');
  });

  test('remote cancellation methods send callId and decode booleans',
      () async {
    const channel = MethodChannel('callwave_flutter/methods');
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'cancelCallRemotely':
          return true;
        case 'isCallRemotelyCancelled':
          return null;
      }
      return null;
    });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    final plugin = MethodChannelCallwaveFlutter();
    expect(await plugin.cancelCallRemotely('c-remote'), isTrue);
    expect(await plugin.isCallRemotelyCancelled('c-remote'), isFalse);

    expect(calls.map((call) => call.method), <String>[
      'initialize',
      'cancelCallRemotely',
      'isCallRemotelyCancelled',
    ]);
    for (final call in calls.skip(1)) {
      final args = call.arguments as Map<dynamic, dynamic>;
      expect(args[PayloadCodec.keyCallId], 'c-remote');
    }
  });

  test('confirmAcceptedCall sends method channel payload', () async {
    const channel = MethodChannel('callwave_flutter/methods');
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    final plugin = MethodChannelCallwaveFlutter();
    await plugin.confirmAcceptedCall('c-123');

    expect(calls.map((call) => call.method), <String>[
      'initialize',
      'confirmAcceptedCall',
    ]);

    final args = calls.last.arguments as Map<dynamic, dynamic>;
    expect(args[PayloadCodec.keyCallId], 'c-123');
  });

  test(
      'registerBackgroundIncomingCallValidator sends accept and decline callback handles',
      () async {
    const channel = MethodChannel('callwave_flutter/methods');
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    final plugin = MethodChannelCallwaveFlutter();
    await plugin.registerBackgroundIncomingCallValidator(
      backgroundDispatcherHandle: 101,
      backgroundCallbackHandle: 202,
      backgroundDeclineCallbackHandle: 303,
    );

    expect(calls.map((call) => call.method), <String>[
      'initialize',
      'registerBackgroundIncomingCallValidator',
    ]);

    final args = calls.last.arguments as Map<dynamic, dynamic>;
    expect(args[PayloadCodec.keyBackgroundDispatcherHandle], 101);
    expect(args[PayloadCodec.keyBackgroundCallbackHandle], 202);
    expect(args[PayloadCodec.keyBackgroundDeclineCallbackHandle], 303);
  });

  test('markMissed sends optional extra metadata', () async {
    const channel = MethodChannel('callwave_flutter/methods');
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    final plugin = MethodChannelCallwaveFlutter();
    await plugin.markMissed(
      'c-456',
      extra: const <String, dynamic>{'outcomeReason': 'cancelled'},
    );

    expect(calls.map((call) => call.method), <String>[
      'initialize',
      'markMissed',
    ]);

    final args = calls.last.arguments as Map<dynamic, dynamic>;
    expect(args[PayloadCodec.keyCallId], 'c-456');
    expect(
      args[PayloadCodec.keyExtra],
      const <String, dynamic>{'outcomeReason': 'cancelled'},
    );
  });

  test('syncCallConnectedState sends connected timestamp payload', () async {
    const channel = MethodChannel('callwave_flutter/methods');
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    final plugin = MethodChannelCallwaveFlutter();
    await plugin.syncCallConnectedState(
      'c-789',
      connectedAtMs: 1700000000000,
    );

    expect(calls.map((call) => call.method), <String>[
      'initialize',
      'syncCallConnectedState',
    ]);

    final args = calls.last.arguments as Map<dynamic, dynamic>;
    expect(args[PayloadCodec.keyCallId], 'c-789');
    expect(args[PayloadCodec.keyConnectedAtMs], 1700000000000);
  });

  test('canScheduleExactAlarms reads method channel result', () async {
    const channel = MethodChannel('callwave_flutter/methods');
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'canScheduleExactAlarms') {
        return false;
      }
      return null;
    });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    final plugin = MethodChannelCallwaveFlutter();
    final allowed = await plugin.canScheduleExactAlarms();

    expect(allowed, isFalse);
    expect(calls.map((call) => call.method), <String>[
      'initialize',
      'canScheduleExactAlarms',
    ]);
  });

  test('requestExactAlarmPermission sends method channel call', () async {
    const channel = MethodChannel('callwave_flutter/methods');
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    final plugin = MethodChannelCallwaveFlutter();
    await plugin.requestExactAlarmPermission();

    expect(calls.map((call) => call.method), <String>[
      'initialize',
      'requestExactAlarmPermission',
    ]);
  });

  test('clearCallState sends call id payload', () async {
    const channel = MethodChannel('callwave_flutter/methods');
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    final plugin = MethodChannelCallwaveFlutter();
    await plugin.clearCallState('c-clear-native');

    expect(calls.map((call) => call.method), <String>[
      'initialize',
      'clearCallState',
    ]);

    final args = calls.last.arguments as Map<dynamic, dynamic>;
    expect(args[PayloadCodec.keyCallId], 'c-clear-native');
  });

  test('takePendingStartupAction decodes startup action payload', () async {
    const channel = MethodChannel('callwave_flutter/methods');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'takePendingStartupAction') {
        return <String, dynamic>{
          PayloadCodec.keyStartupActionType: 'callback',
          PayloadCodec.keyCallId: 'missed-1',
          PayloadCodec.keyCallerName: 'Ava',
          PayloadCodec.keyHandle: '+1 555 0101',
          PayloadCodec.keyCallType: 'video',
          PayloadCodec.keyExtra: <String, dynamic>{'roomType': 'conference'},
        };
      }
      return null;
    });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    final plugin = MethodChannelCallwaveFlutter();
    final action = await plugin.takePendingStartupAction();

    expect(action, isNotNull);
    expect(action!.type, CallStartupActionType.callback);
    expect(action.callId, 'missed-1');
    expect(action.callType, CallType.video);
    expect(action.extra, <String, dynamic>{'roomType': 'conference'});
  });
}
