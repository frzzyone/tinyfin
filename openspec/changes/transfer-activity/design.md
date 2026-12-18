# Design

## Context

- **Downloads** (`App/Shared/Downloads/Downloads.swift`) holds the records, their status, and
  `received[id]` bytes for those under way (`fraction(_:)`). The background download session wakes
  the app when a file finishes (`DownloadManager`).
- **The car sync** (`CarSyncModel`) holds `queuedPaths`, `sending[itemId]`, `sendingRate[itemId]`
  and `carFiles`. `CarUploadManager` feeds it, through ordinary sessions while the app is open and
  background sessions otherwise; those also wake the app when a file finishes.
- The iPhone app has no extension today; the TV app has one (`TinyJellyfinTopShelf`), a pattern to
  copy in project.yml.
- iOS rules for Live Activities: `Activity.request` only from the foreground; updates and `end`
  also from the background while the app has runtime; a budget on frequent updates; no push here.

## Goals / Non-Goals

**Goals:** one activity for both directions; truthful numbers (no live rate while suspended); all
logic that decides what to show unit-tested on the Mac; the extension only renders.

**Non-Goals:** push updates, notifications when done, controls (pause/cancel) in the activity, Mac
and Apple TV.

## Decisions

### `TransferSummary`: pure, shared, tested

`App/Shared/Downloads/TransferSummary.swift` (compiled into the Mac test target like the rest of
Downloads): from the download records and their received bytes, and the car's queued paths with
their sizes, progress and rate, it returns `TransferActivityState?` (nil when nothing moves):
- `downloads: Line?` with titles left, bytes done and total;
- `car: Line?` with titles left, bytes done and total, and the rate (dropped when `live` is false);
- `done: String?` for the closing state ("Car is up to date", "Downloads finished", or both).

`TransferActivityState` is a plain `Codable, Hashable` struct with no ActivityKit import, so the Mac
tests can use it; an iOS-only extension makes `TransferActivityAttributes: ActivityAttributes` with
it as `ContentState`. The file holding the attributes is compiled into both the app and the
extension.

Overall percentage is bytes done over bytes total per direction (a big film counts more than a
poster), titles left counts titles with anything still to move.

### `TransferActivityController` (App/iOS)

- Observes `Downloads` and `CarSyncModel` (Observation) and recomputes the summary on change,
  throttled to one update a second while in the foreground.
- Starts the activity when the summary turns non-nil and the app is in the foreground (also on
  coming to the foreground with transfers running). Ends it, after showing the done state for about
  4 s (`dismissalPolicy: .after`), when the summary turns nil.
- On leaving the foreground it pushes one update with `live = false` (no rate), so a locked screen
  never shows a frozen rate as if live. Background wakes (file finished) update it again.
- One activity at a time; an orphan from an earlier launch (`Activity.activities`) is adopted or
  ended at launch.

### Extension `App/TransferActivity`

A `WidgetBundle` with an `ActivityConfiguration` for the Lock Screen (two lines with progress bars)
and the Dynamic Island (compact: an arrow and the percentage; expanded: the lines; minimal: an
arrow). Colours from `BrowserStyle` values copied as constants (the extension doesn't link the app).
Target: iOS 17, `app-extension`, bundle id `app.tinyjellyfin.Tinyfin.transfers`, extension point
`com.apple.widgetkit-extension`, WidgetKit/SwiftUI/ActivityKit only. The iPhone Info.plist gets
`NSSupportsLiveActivities = YES`.

### Distribution

The extension needs its bundle id registered and its own App Store profile (made through the App
Store Connect API like the app's), and the archive/export maps both bundle ids to profiles.

## Risks / Trade-offs

- While suspended the activity only moves per finished file; a single 5 GB film shows one jump.
  Stated in the spec; no workaround without push.
- A transfer started from the Sync to Car shortcut has no activity until the app is opened.
- The update budget: one a second is within what iOS allows for a foreground app.
