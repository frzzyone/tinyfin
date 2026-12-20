# Tasks

Section 1 needs no Xcode (Swift package tests); the rest needs Xcode on this Mac.

## 1. CarSync package (no Xcode needed)

- [x] 1.1 `Packages/CarSync` (Foundation only, same platforms as JellyfinKit) with `CarContract` Codable types for info, pair, catalog, files, want, played, ack and errors; add it to project.yml and CI (Linux and macOS jobs); verify with coding tests against JSON copied from the contract (unknown fields ignored, camelCase, missing optional fields)
- [x] 1.2 `CarNames`: `video.<ext>`, `poster.jpg`, `sub.<n>.<lang>[.forced][.default].srt|.sup`, `und` for no language, every result matching `^[0-9a-f]{32}/[A-Za-z0-9][A-Za-z0-9._-]{0,63}$`; verify with tests (forced+default order, a three-letter and a missing language, an id that isn't 32 hex is refused)
- [x] 1.3 `MP4Layout`: reads top-level atoms (32- and 64-bit sizes) and says moov-before-mdat, moov-after-mdat, or not MP4; verify with small generated files of each layout, a 64-bit `mdat`, and a truncated file
- [x] 1.4 `CarPlan` (pure): from phone titles, car files and info, tombstones, wants, queued task ids and server/user ids, produce catalog, DELETEs (tombstones only, not for playing files), small files to send, videos to enqueue (want newest first, then rank, smaller first among equals; within freeBytes − reserve − queued bytes; none twice; none whose subs/poster are missing in the car) and guards (`accountMismatch`, `confirmRemoval` above half of the car's videos); verify with a test per rule, including sign-out (empty phone list, no tombstones → nothing removed)
- [x] 1.5 `scripts/test-car-box.py`: a stateful stub of the contract (pairing with a fixed code and lockout, token check, in-memory files with .part and rename, 507/409/401 switches, early answers that keep draining the body, want and played with seq/ack); and `CarClient`: probe (.2–.14 configurable to 127.0.0.1 ports in tests), pair, info, files, catalog, small PUT, DELETE, want, played, ack, typed errors; verify with tests against the stub (probe finds the stub among dead addresses within ~2 s, 401 → `unauthorized`, 507 carries freeBytes, early 409 on a 20 MB PUT arrives as a status not a connection error, a 507 after the body stops the queue, a lost race ends in `incomplete` as final, ack removes events; the stub also covers the box v0.5 additions in design.md)
- [x] 1.6 Run `swift test --package-path Packages/CarSync` on this Mac (Command Line Tools) or rely on CI if XCTest is missing; record which (runs on this Mac with Xcode 27.3: 40 tests, 0.25 s; also in both CI jobs)

## 2. Phone data

- [x] 2.1 Tombstones: `Downloads.delete` (user and planner) records the id in `car-removed.json`; sign-out (`deleteAll`) records none; verify with AppLogicTests (user delete, Smart Downloads replacement and a Downloads-for-you rotation each leave a tombstone; sign-out leaves none)
- [x] 2.2 `CarTitles`: done records → `CarTitle`s with real file sizes, runtime from RunTimeTicks else the file's duration, subtitle names from streams whose files exist, resume and played from `userData`, rank (Next up first episodes, started films, the rest), progressive from `MP4Layout`; verify with tests on fake records (a TS copy, an MKV original, a moov-at-end MP4, an item with no runtime)
- [x] 2.3 Car played events → `ProgressQueue.record` with the phone's time and the event's played flag, and the download's `userData` updated; verify with a test (a played event marks the record played; a position-only event moves the resume point)

## 3. Sync and uploads (iPhone)

- [x] 3.1 `CarUploadManager`: background session `app.tinyjellyfin.Tinyfin.car`, one connection per host, PUT `uploadTask(fromFile:)`, `taskDescription = <itemId>.video`, progress map, 4xx/5xx final, connection errors retried up to 3 times, app-delegate background completion handler; want cancels the running task unless >80% sent
- [x] 3.2 `CarSyncCoordinator`: the contract's order (probe → info + files → played → persist → ack → plan → DELETEs → catalog → small files over a plain session → want → enqueue), one sync at a time, triggers on foreground and on the hotspot link appearing while active; never while it would disturb playback (no work on the player's queue; uploads read files only)
- [x] 3.3 Pairing: token in `KeychainTokenStore` as `car.<boxId>`, paired box id in defaults, a new box id or 401 → pairing offered in the foreground; reword `NSLocalNetworkUsageDescription` in project.yml
- [x] 3.4 `SyncToCarIntent` (`openAppWhenRun = false`): probe retry every 2 s for ~15 s, sync without pairing or prompts, finish within ~30 s; an App Shortcut phrase so it shows in Shortcuts
- [x] 3.5 Run the sync against `test-car-box.py` from the iPhone simulator (`TJ_SERVER`/`TJ_USER` demo server, one `TJ_DOWNLOAD`), with a DEBUG hook pointing the probe at the stub: the catalog, poster, subtitles then video arrive; delete the download and sync again: the car removes it; sign out: nothing removed

## 4. Downloads UI

- [x] 4.1 Car states per row (In car, Sending n%, Waiting for car, Waiting for space, Couldn't send with Try again) and the car's free space, shown only once a box has been paired; pairing sheet with the code field and the box's answers (open the app on the car, wrong code, locked); Replace and the removal confirmation; screenshots on the simulator against the stub of each state, and of Downloads with no car (unchanged)

## 5. Real devices and wrap-up

- [x] 5.1 First, on the user's iPhone with the box (or the Mac box server on the same hotspot): background uploads reach 172.20.10.x with the phone locked; record the result in design.md before building 3.1 further (fallback: foreground uploads)
- [x] 5.2 End to end with the tinybox session's Mac-runnable box server and `tboxdrop/test_contract.py`, kept outside the repo
- [x] 5.3 README (Downloads paragraph: the car), BACKLOG (resumable uploads, DV P5 car copy if needed), `manual-checklist.md` (Shortcuts automation with Wait 45 s, playing while arriving in the car, watched in the car reaches Jellyfin, sign-out leaves the car, another account → Replace); `openspec validate car-sync --strict` where the CLI is available

## 6. After the first car test

- [x] 6.1 Subtitles in the user's languages: `SubtitleLanguages` (JellyfinKit) from the device's languages and the Jellyfin profile's subtitle language (`subtitleLanguagePreference`), plus forced/default; downloads fetch only those and older downloads are trimmed at the sync; verify with JellyfinKit and Downloads tests
- [x] 6.2 One upload list, title by title with a tapped title first, each title's small files just before its video; everything through the background (large and small sessions); verify with CarPlan and CarSyncModel tests
- [x] 6.3 Car test on TestFlight 1.5.1 (30), 2026-12-18: the box answered 201 and listed every title; the phone showed 36 MB/s, and with the phone locked the transfer went on for over two minutes (background sessions, any network)
- [ ] 6.4 Playback on the box (box side, tinybox): titles in the car don't play yet
- [x] 6.5 Resume (contract v1.2): `partial` in /v1/files, Content-Range PUTs from a slice of the rest, 409 offset/size; leftovers dropped on a foreground launch, ledger paths relative, no PUT unless the file is the planned size; verify with CarSync tests against the stub (cut at 5 MB, resumed) and on the simulator (cut at 10 MB, the remaining 24.6 MB sent)
- [ ] 6.6 In the car with the box on v1.2: a film cut off by turning the car off resumes, and titles play
- [x] 6.7 "Always something to watch" (with the box's Up next work): sending order in progress → next episodes → newest; catalog v1.3 `addedAt`/`lastPlayedAt`/`seriesId`; positions refreshed from Jellyfin (at most every 15 minutes); "Queued for car"; the Shortcuts tip; reviewed (Fable) and the findings fixed
- [x] 6.8 Sync with the app in the background or the phone locked (user, 2026-12-20: it only ran in the foreground and unlocked): a sync and the hand-over of uploads to the background sessions ask iOS for time (`BackgroundTime`); a download that finishes in the background syncs the car (`Downloads.onFinished`); the background refresh syncs the car too; verify with tests (keepAlive held and released, onFinished called)
- [x] 6.9 A download whose PlaybackInfo request loses the connection (cellular) stays queued instead of failing for good; a failed row in Downloads says Try again and retries on a tap
- [ ] 6.10 On the phone: lock it right after the sync starts near the car; the titles still arrive
- [x] 6.11 Fable review of 6.8–6.9, findings fixed: the session is restored at launch (a Shortcut, a finished download or a refresh can launch with no view, and every sync needs it); a download deleted while its PlaybackInfo is out stays deleted; a cancelled request stays queued; the refresh stops and completes on expiry; a finishing download holds background time until the car sync starts; a sync asked for during one runs once more after; a non-interactive sync no longer leaves "Searching"; startNext can't begin one record twice
- [x] 6.12 Downloads page: a failed row tries again on a tap (no extra button); "Downloads" heading with an amber refresh on its line (tries failed ones again, syncs with the server and the car) and "used / 30 GB" under it, replacing the Downloads-for-you note
- [x] 6.13 iOS "disk writes" report (build 33: 1.07 GB in 10 min, memory 75 → 614 MB): resumed uploads copied the unsent rest of the video into a slice on every foreground/background switch, holding 8 MB chunks until the copy ended. Now a resume while the app is open streams the file from the offset (no copy); a background resume copies once and reuses that slice for a retry from the same offset; the copy frees each chunk. Verified on the simulator against the stub with saved bytes: cut at 10 MB, resumed 0.3 s later from 10,000,000, the box's file identical (SHA-256) and no slice written; a download finished in the background synced and uploaded on its own
