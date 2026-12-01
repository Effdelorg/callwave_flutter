# callwave_flutter Example

This example app demonstrates the public API of `callwave_flutter`.

## Run

```bash
flutter pub get
flutter run
```

## Manual Test Flows

1. Tap `Notif Permission` (Android 13+).
2. Tap `FullScreen Permission` (Android 14+).
3. Tap `Incoming` to show the incoming call UI.
4. Tap the incoming call details to open custom Flutter call UI.
5. Tap `Accept` or `Decline` from that custom UI.
6. Check the in-app event log.
7. Change `Incoming Timeout (seconds)` to test values like `15`, `30`, or `45` without editing code.

Incoming flow selector:
- `Realtime` keeps the old behavior: native accept goes straight into
  `Connecting...` and opens the call screen.
- `Validated Allow` is mainly a terminated/cold-start demo in this example:
  native accept waits for a short async validation, then opens the call.
- `Validated Reject` waits for validation and then converts the accept into
  missed-call handling without opening the call screen or forcing the app back
  to foreground. In this example, it is mainly a terminated/cold-start demo.
- If the app is already in foreground or background, those validated modes
  still run validation, but the result stays on the live Flutter/system path
  instead of using the startup handoff UI.

Accepted ongoing notification checks (Android):
- Accept an incoming call so the ongoing call notification appears.
- Try to swipe the ongoing notification away. It should stay visible.
- Tap the notification body/details area. The app should open to the ongoing call UI.
- Expand the ongoing notification. It should expose only `End call` (no snooze action in app-provided controls).
- Tap `End call` and confirm the call ends and the ongoing notification is removed.
- After the call has ended and the notification is removed, tapping stale UI should not reopen a call screen.

Outgoing ongoing notification checks (Android):
- Tap `Outgoing Audio` or `Outgoing Video`.
- Confirm the native notification title is `Call Ongoing`.
- Try to swipe the ongoing notification away. It should stay visible.
- Tap the notification body/details area. The app should open to the ongoing call UI.
- Expand the ongoing notification. It should expose only `End call`.
- Tap `End call` and confirm the call ends and the ongoing notification is removed.
- After the call has ended and the notification is removed, tapping stale UI should not reopen a call screen.

Missed notification custom text example (Android):
- In `Missed Notification Text`, enter `You missed a notification from {name}.`
- Tap `Incoming Audio` to create the call payload with that text.
- Tap `Missed` for the same call ID.
- Confirm the missed-call notification body uses your custom text, for example `You missed a notification from Ava.`

iOS missed-call foreground:
- With the example open, tap `Incoming`, then `Missed` (or let timeout fire).
- On iOS 13 the missed-call alert should appear immediately.
- On iOS 14+ the missed-call banner should appear, and the item should also
  be in Notification Center.

Note: the custom missed text is read from the call payload created by `Incoming` or `Outgoing`. If you tap `Missed` before starting a call, or edit the text after starting the call, Android will use the older/default payload instead.

Note: the custom incoming screen trigger on notification/details tap is Android behavior. iOS uses CallKit system incoming UI.

Remote-cancellation checks (Android and iOS):
- Show an incoming call, then invoke `cancelCallRemotely(callId)` from your
  signaling or background push handler. Ringing and call UI should close, and
  one missed notification should retain the caller details.
- Repeat cancellation and call `reconcileRemoteCancellations()`. The notification
  should remain. Dismiss it, then repeat: it must not reappear.
- Repeat while accepted but still connecting, and while validation is pending.
  A late validation result must not reopen the call or post another notification.
- Verify a connected call is unaffected and an outgoing cancellation has no missed
  notification. A completed decline or timeout must not be replaced by cancellation.
- Tap the notification body and Call Back, including after process restart, and
  verify the caller context. Repeat with the app foregrounded, backgrounded, and
  on the lock screen.
- Deny notification permission: cancellation must still close the call. Grant
  permission and reconcile to retry pending notification work.
- Deliver cancellation before the incoming payload: no ringing; one missed
  notification appears once the incoming payload arrives. On iOS, CallKit still
  reports and immediately ends the incoming presentation.

Cold-start example:
- Trigger `Incoming`.
- Kill the app (or swipe it away).
- In `Realtime`, tap `Accept` on the incoming UI shown. The app opens the call
  flow immediately and shows the ongoing call notification.
- In `Validated Reject`, tap `Accept` on the incoming UI shown. The example
  runs validation in a transient native Android bridge and resolves directly
  into missed-call handling without showing the Flutter call UI.
- In `Validated Allow`, tap `Accept` on the incoming UI shown. The example
  waits for validation and then opens the call only after approval.
- If the app was only in background, `Validated Reject` should stay off the
  foreground and end in missed-call handling.

Timeout behavior:
- Foreground/background: if `CallScreen` is open and the call times out, the
  screen auto-returns to the previous route.
- Terminated/cold-start timeout: no in-app back navigation is forced; rely on
  system handling (for Android this is the missed-call notification).
