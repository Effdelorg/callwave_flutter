# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.5.1] - 2026-12-02

### Changed

- Remote cancellation now shows a missed-call notification for incoming calls before connection. Outgoing and connected calls retain their existing behavior; the API and single `ended` event are unchanged.

## [0.5.0] - 2026-11-28

### Added

- `CallwaveFlutterPlatform.cancelCallRemotely` and `isCallRemotelyCancelled`, with defaults that record nothing and return `false`.

## [0.4.0] - 2026-11-04

### Added

- `RingbackStartMode` and `CallDataDto.ringbackStartMode`, preserved by `copyWith`
  and payload serialization. Missing or unknown wire values use `automatic`.
- `allowOutgoingRingback(callId, requestId: ...)`,
  `reportOutgoingCallScreenVisible(callId, requestId: ...)`, and
  `reportOutgoingCallScreenHidden(callId, requestId: ...)` platform methods.
  Each has a default no-op implementation for custom platforms.

## [0.3.0] - 2026-10-28

### Added

- `CallDataDto.playRingback` (wire key `playRingback`, defaults to `true` when missing).
- `CallDataDto.maxRingbackSeconds` (wire key `maxRingbackSeconds`, defaults to `120` when missing).

## [0.2.0] - 2026-04-23

### Changed

- Breaking: minimum SDK constraints are now Dart `^3.11.0` and Flutter
  `>=3.41.0` to align with the iOS Swift Package Manager migration.

## [0.1.3] - 2026-03-10

### Added

- `canScheduleExactAlarms()` and `requestExactAlarmPermission()` on
  `CallwaveFlutterPlatform` with default implementations (no-op / return true)

## [0.1.2] - 2026-03-07

### Added

- `CallStartupActionDto` and `CallStartupActionType` for missed-call startup actions
- `takePendingStartupAction()` on `CallwaveFlutterPlatform` for one-shot actions
  captured before Flutter finished initializing
- `PayloadCodec.startupActionToMap` and `safeStartupActionFromMap` for wire encoding

## [0.1.1] - 2026-03-05

### Changed

- Extended pubspec description for pub.dev
- README enhanced with "Why callwave_flutter?" and platform status details

## [0.1.0] - 2025-03-04

### Added

- Initial release of callwave_flutter_platform_interface
- Abstract `CallwaveFlutterPlatform` extending `PlatformInterface`
- DTO models: `CallDataDto`, `CallEventDto`
- `PayloadCodec` for Dart map ↔ DTO conversion
- Enums with wire serialization: `CallEventType`, `CallType`, `PostCallBehavior`
