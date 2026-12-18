# Tasks

On hold (2026-12-18, the user): proposed and validated, not started.

## 1. What the activity shows (tested on the Mac)

- [ ] 1.1 `TransferActivityState` (plain Codable/Hashable: downloads line, car line with rate, done text) and `TransferSummary.make` from download records + received bytes and the car's queued paths, sizes, progress and rate; nil when nothing moves; rate dropped when not live; verify with tests (download only, car only, both, a finished direction becomes the done text, bytes-weighted percentage, no rate when suspended)

## 2. Extension

- [ ] 2.1 `TransferActivity` widget extension target in project.yml (iOS 17, bundle id `app.tinyjellyfin.Tinyfin.transfers`), `TransferActivityAttributes` shared by app and extension, `NSSupportsLiveActivities` in the iPhone Info.plist; Lock Screen and Dynamic Island (compact, expanded, minimal) views; build the iPhone app with the extension embedded

## 3. Controller

- [ ] 3.1 `TransferActivityController` (App/iOS): starts in the foreground when something moves (and on returning to the foreground), updates at most once a second, pushes a not-live update on leaving the foreground, updates on background wakes, ends with the done state for ~4 s, adopts or ends an orphan at launch; wire into the app and the two upload/download managers' wake paths

## 4. Check and ship

- [ ] 4.1 On the iPhone simulator with the car stub (`TJ_CAR_BOX`, `slowPut`) and a demo download: the activity appears, shows both lines, updates, shows "Car is up to date" and goes; screenshots of the Lock Screen and the Dynamic Island
- [ ] 4.2 Register the extension's bundle id and make its App Store profile; export maps both bundle ids; README (Downloads paragraph), `manual-checklist.md` (locked phone in the car: the activity moves on per finished title), `openspec validate transfer-activity --strict`
