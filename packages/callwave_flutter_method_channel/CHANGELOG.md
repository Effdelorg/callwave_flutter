# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.5.1] - 2026-12-02

### Changed

- Remote cancellation now shows a missed-call notification for incoming calls before connection. Outgoing and connected calls retain their existing behavior; the API and single `ended` event are unchanged.
- Preserve notifications during Dart/native cleanup and deduplicate submissions across reconciliation, delayed callbacks and process restarts. Retain failed or denied submissions for retry.
- Require `callwave_flutter_platform_interface: ^0.5.1` and align the iOS podspec version to `0.5.1`.

## [0.5.0] - 2026-11-28

### Added

- Remote cancellation on Android and iOS: a persisted record (24-hour TTL) shared by every engine in the process, checked before incoming presentation, accept/decline handling, accept confirmation, timeouts, missed-call marking, and restoration. Cancelled calls end without missed-call UI; iOS reports `.remoteEnded` to CallKit.
- iOS: an incoming call shown after its cancellation is still reported to CallKit and ended immediately, as PushKit requires.

### Fixed

- Android: tearing down one Flutter engine (such as a background messaging isolate) no longer cuts off another engine's event listener.
- Android: the lock-screen incoming activity closes when its call is remotely cancelled.
- iOS: a call ended before CallKit finished presenting it is no longer persisted or given a timeout.
- iOS: every Flutter engine in the process now shares one CallKit provider and call state (matching Android). A background engine no longer creates a second `CXProvider`, restores a duplicate of the live call, or handles notification responses twice.
- Android and iOS: tearing down a background engine no longer stops another engine's outgoing ringback or clears its activity.
- Android: an event a failing listener could not take is delivered to the previous listener instead of waiting in the buffer.

### Changed

- Updated `callwave_flutter_platform_interface` to `^0.5.0` and the iOS podspec
  version to `0.5.0`.

## [0.4.0] - 2026-11-04

### Added

- Android and iOS support for `ringbackStartMode: appControlled`.
- Attempt-specific `allowOutgoingRingback` and
  `reportOutgoingCallScreenHidden` channel methods.
- `reportOutgoingCallScreenVisible` channel method for screen readiness.
- Ringback settings in native event metadata so automatically created outgoing
  sessions receive the correct playback mode, enabled flag, and duration cap.

### Changed

- Android defers automatic ringback until screen readiness.
- App-controlled mode requires visibility and host permission on both platforms;
  iOS also requires CallKit audio activation.
- iOS ringback duration caps start at successful playback and remain unchanged
  across audio reactivation.
- Repeated iOS outgoing setup preserves connection and playback state without
  requesting another CallKit start transaction.
- Updated `callwave_flutter_platform_interface` to `^0.4.0` and the iOS podspec
  version to `0.4.0`.

### Fixed

- Stale CallKit completions and actions cannot clean up a replacement call.
- Engine teardown stops iOS ringback and invalidates pending playback.

## [0.3.0] - 2026-10-28

### Added

- Outgoing calls now play a ringback tone until the call connects (`syncCallConnectedState`) or ends. Opt out per call with `playRingback: false`. A per-call safety cap (`maxRingbackSeconds`, default 120; missing or non-positive values fall back to 120) stops the tone if the host never reports the call connected or ended. Android uses `ToneGenerator.TONE_SUP_RINGTONE` on the voice-call stream and leaves audio mode/routing to the host; it also stops when the Flutter engine detaches and is not restarted when an engine re-attaches. iOS plays a synthesized 440/480 Hz tone once CallKit activates the audio session, sets `.playAndRecord`/`.voiceChat` only if the category is not already `.playAndRecord`, and restarts the tone after audio route changes.

### Fixed

- iOS: `CXStartCallAction` is now fulfilled by the provider delegate, so CallKit activates the audio session for outgoing calls.
- iOS: `CXCallController` and `reportNewIncomingCall` completions now run on the main queue. They previously ran on a private CallKit queue and mutated call state concurrently with method-channel calls.

### Changed

- Updated `callwave_flutter_platform_interface` constraint to `^0.3.0`.
- iOS podspec version is now `0.3.0`.

## [0.2.1] - 2026-09-11

### Fixed

- iOS 13: foreground missed-call notifications use `.alert` presentation
  options. `.banner` and `.list` remain iOS 14+ only.

## [0.2.0] - 2026-04-23

### Added

- iOS: Swift Package Manager support via the Flutter `FlutterFramework`
  package dependency.
- iOS: bundled Apple privacy manifest declaring `UserDefaults` access for
  plugin-owned call state.

### Changed

- Breaking: minimum SDK constraints are now Dart `^3.11.0` and Flutter
  `>=3.41.0`.
- Moved iOS Swift sources into the shared SPM source layout while preserving
  CocoaPods support through the podspec.
- Updated `callwave_flutter_platform_interface` dependency to `^0.2.0`.

## [0.1.6] - 2026-03-19

### Fixed

- iOS: `CXCallController` completion errors for outgoing start and end no longer
  emit false success; outgoing failure rolls back state and emits `ended` with
  `outcomeReason`; end failure emits `ended` with `outcomeReason` without clearing
  native UUID mapping so `endCall` can be retried
- iOS: `reportNewIncomingCall` failure now emits `declined` with `outcomeReason`
  after rollback (previously silent to Flutter)
- iOS: background accept validation and decline reporting use an 8s timeout
  matching Android (`IOSBackgroundValidator`), with idempotent completion if the
  channel returns after timeout

## [0.1.5] - 2026-03-10

### Added

- `canScheduleExactAlarms()` and `requestExactAlarmPermission()` for Android 12+
  exact alarm scheduling (call timeout reliability)
- Android: `DeclineReportBridgeActivity` for headless decline reporting when app
  is terminated
- Android: `IncomingRingtoneController` and `IncomingCallStore` for ringtone
  behavior and incoming call state
- Android: Exact alarm scheduling for call timeout (replaces inexact alarms)
- iOS: `BackgroundValidatorRegistrationStore` and `IncomingCallStore` for
  background decline handling

### Changed

- Android: Notification channel ID bumped to v3 for incoming calls
- Android: Decline from full-screen UI routes through bridge when background
  validator is registered

## [0.1.4] - 2026-03-07

### Fixed

- Tightened `callwave_flutter_platform_interface` constraint to `^0.1.2` for
  pub.dev compatibility scoring

## [0.1.3] - 2026-03-07

### Added

- Missed-call notifications on iOS with "Call Back" action and tap-to-open
- `takePendingStartupAction` method for cold-start handoff of missed-call actions
- Android missed-call notification content intent (tap body opens app with
  `ACTION_OPEN_MISSED_CALL`)
- Headless decline reporting for terminated incoming calls on Android and iOS,
  with missed-call fallback when the background Dart callback fails

### Changed

- **Android**: `CallNotificationManager.showMissedCall` now requires `contentIntent`
  in addition to `callbackIntent`
- **iOS**: `requestNotificationPermission` now requests permission via
  `UNUserNotificationCenter` instead of always returning `true`

## [0.1.2] - 2026-03-06

### Added

- Customizable missed call notification body text via
  `androidMissedCallNotificationText` in call payload extra

### Changed

- Outgoing calls now show ongoing notification with open/end intents (replaces
  separate outgoing notification)
- Ongoing call notification shows "Call Ongoing" title and "CallerName (type)"
  body
- Improved event emission when user opens app from ongoing call notification
  (accept vs started)

## [0.1.1] - 2026-03-05

### Changed

- Extended pubspec description for pub.dev
- README enhanced with "Why callwave_flutter?" and platform status details

## [0.1.0] - 2025-03-04

### Added

- Initial release of callwave_flutter_method_channel
- `MethodChannelCallwaveFlutter` implementation of `CallwaveFlutterPlatform`
- MethodChannel and EventChannel bridge for call operations and events
- Android implementation: full-screen call intents, notifications, timeout scheduling (`AlarmManager`)
- iOS implementation: CallKit integration via `CXProvider` and `CXCallController`
- Event buffering for cold-start delivery (max 50 events, 10-minute TTL)
