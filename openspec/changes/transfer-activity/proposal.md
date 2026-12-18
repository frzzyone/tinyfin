# Proposal

## Why

Downloads and the car sync move gigabytes in the background, but the only place to see them is the
Downloads tab. The user wants to see what is moving from the Lock Screen and the Dynamic Island,
especially in the car with the phone locked.

## What Changes

- An iPhone Live Activity shows what Tinyfin is moving, in one activity for both directions:
  downloads from the server to the phone, and titles going from the phone to the car box. For
  example "Sending to car · 2 of 5 · 36 MB/s" and "Downloading · 3 titles · 42%".
- It starts when a transfer starts while the app is on screen, and ends with a short "done" state
  once nothing is moving. With both directions active it shows both lines.
- It updates live while the app runs. While the app is suspended (phone locked), iOS only gives
  Tinyfin time when a file finishes, so the activity moves on title by title then rather than
  continuously.
- No settings, no push updates (there is no server of ours to send them). The system's own Live
  Activities switch in Settings turns it off.
- Out of scope: the Mac and Apple TV apps, notifications when done, pausing or cancelling from the
  activity.

## Capabilities

### New Capabilities

- `iphone-transfer-activity`: the Live Activity that shows downloads and car sync progress on the
  Lock Screen and in the Dynamic Island: when it starts, what it shows, how it updates, and when it
  ends.

### Modified Capabilities

None.

## Impact

- App/Shared/Downloads: `TransferSummary`, a pure function from the download records and the car
  sync's queue and progress to what the activity shows; unit-tested on the Mac.
- App/iOS: a controller that starts, updates (throttled) and ends the activity, fed by `Downloads`
  and `CarSyncModel`, including when the background sessions wake the app.
- A new widget extension target (`App/TransferActivity`, WidgetKit + ActivityKit) that only
  renders; `NSSupportsLiveActivities` in the iPhone Info.plist; its bundle id
  `app.tinyjellyfin.Tinyfin.transfers` needs an App Store profile for TestFlight.
- No new third-party dependency.
