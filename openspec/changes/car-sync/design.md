# Design

## Context

The car box (CarLinkit Tbox, Android 13, mpv-based player "Tinyfin Car", built in the tinybox
project) joins the iPhone's Personal Hotspot at a 172.20.10.x address and serves a small HTTP API on
port 8765. Its side and the contract were designed together with the tinybox session; the
contract (v1.1) is copied at the end of this file and is the source of truth for wire details.

On the phone, downloads live in Application Support/Downloads/<itemId>/ (`DownloadStore`):
`record.json` (the `BaseItem` with its downloaded `MediaSourceInfo`, `isCopy`, sizes,
`timelineOffset`), `media.<ext>`, `poster.jpg` (series poster for episodes, 300 px high),
`sub-<index>.srt|.sup`. Server copies are progressive MPEG-TS starting at ~1.44 s; originals are the
library file. `DownloadManager` runs one background download session (Wi-Fi only). Viewing done on
the phone goes through `Downloads.played` into `ProgressQueue` (persisted, flushed to Jellyfin when
reachable). `Downloads.delete(_:byUser:)` is the one path for user deletes and planner removals;
`Downloads.signOut` uses `DownloadStore.deleteAll`.

For a server copy, `record.json` keeps the source's stream facts (only size scaled), so it is not
evidence of what the file holds; the file itself is.

This Mac has no Xcode yet; the CI (Linux and macOS) runs the packages' tests.

## Goals / Non-Goals

**Goals:** the car mirrors the phone's downloads with no user action after pairing; car viewing
reaches Jellyfin; a title can be played in the car before it arrives; nothing about the car shows
for users without one; the sync never disturbs playback on the phone.

**Non-Goals:** car copies or re-encoding, resumable uploads, streaming from Jellyfin to the
car, the Mac and Apple TV apps, a settings screen.

## Decisions

### A Foundation-only `CarSync` package

Everything that isn't UIKit or URLSession-background glue goes into `Packages/CarSync` (depends on
nothing; no JellyfinKit types cross into it):
- `CarContract`: Codable types for info, pair, catalog, files, want, played, errors.
- `CarClient`: the contract over `URLSession` (a plain session for everything except video PUTs):
  probe of .2–.14 in parallel with a 2 s timeout, pair, info, files, catalog, small PUTs, DELETE,
  want, played, ack; maps statuses to typed errors.
- `CarPlan`: given the phone's titles (`CarTitle`: itemId, kind, watch-likelihood rank, files with
  sizes, runtime, resume), the car's files and info, tombstones, wants, tasks already queued, and
  server/user ids, it returns the catalog, the DELETEs, the small files to send, the videos to
  enqueue in order within the budget, and any guard that stops the sync (`accountMismatch`,
  `confirmRemoval(count, total)`). Pure, so every rule has a unit test.
- `CarNames`: `video.<ext>`, `poster.jpg`, `sub.<n>.<lang>[.forced][.default].<ext>` checked
  against the contract's path pattern.
- `MP4Layout`: reads top-level atoms of an MP4/MOV and says whether `moov` comes before `mdat`.

Why a package rather than App/Shared: it is the only way to test this logic on Linux CI and on this
Mac before Xcode is installed, and it keeps the box protocol out of the app's models. JellyfinKit is
the Jellyfin client; the car protocol doesn't belong there.

### The app side

- `CarTitles` (App/Shared/Downloads) maps done `DownloadRecord`s to `CarTitle`s: sizes from the
  folder, runtime from `RunTimeTicks` else `MediaFileInfo.read(file)`, language and flags from the
  record's subtitle streams (whose files exist), resume from the record's `userData`, and the rank
  (Next up first episode per series, then started films, then the rest).
- Tombstones: `Downloads.delete` appends the item id to `car-removed.json` in the store root (both
  user and planner removals). Sign-out goes through `DownloadStore.deleteAll`, which writes none
  and also clears the file: removals not yet confirmed by the car are dropped, and those titles
  stay in the car until Replace/clean up (acceptable; sign-out is rare). A tombstone is dropped once
  the car has no file under that id.
- Car events: each `played` event becomes `ProgressQueue.record(itemId:positionSeconds:runtimeSeconds:at: now)`
  with `played` honoured, and updates the download's `userData` like a phone play. Persisted before
  the ack.
- `CarSync` coordinator (App/iOS): one sync at a time; the steps in the contract's order; foreground
  triggers (scene active, NWPathMonitor seeing the hotspot interface while active) and the intent.
- `CarUploadManager` (App/iOS): a second background `URLSession`
  (`app.tinyjellyfin.Tinyfin.car`), `httpMaximumConnectionsPerHost = 1`, `uploadTask(with:fromFile:)`
  with PUT, `taskDescription = itemId + ".video"`; progress into an observable map for the
  Downloads rows. Want handling cancels the running task unless >80% sent.
- `SyncToCarIntent` (App/iOS, App Intents, `openAppWhenRun = false`): probe retry 15 s, then the
  sync without pairing or prompts; guards that need the user are left for the foreground.
- Token: `KeychainTokenStore` with account `car.<boxId>`; the paired box id in the app's defaults.
- The catalog's `serverId` is the server's address (`client.baseURL`), not Jellyfin's
  `/System/Info` id: syncs happen in the car, where the server is often out of reach, and the
  address is always known. It only has to tell accounts apart.
- The coordinator lives in App/Shared (`CarSyncModel`, behind a `CarUploadTransfer` protocol like
  `DownloadTransfer`), so the Mac test target drives it against `test-car-box.py`; only the
  background session (`CarUploadManager`), the intent and the views are iPhone-only.
- `CarUploadManager` writes its queue (item, path, file, size, attempts) to `car-uploads.json` but
  not the box's address or token: after a relaunch a retry waits for the next sync, which hands
  the client over again.
- The phone isn't told when the box joins its hotspot, so while the app is open and the paired car
  hasn't been found, it looks again every 20 s. A download that finishes while the app is open
  starts a sync too (found on the simulator: otherwise it waited for the next foreground).
- The car's file list is kept in the app's defaults (`car.files`), so a title stays In car while
  the car is off; a sync replaces it with what the box reports.
- Simulator runs (task 3.5, 2026-12-18): DEBUG hooks `TJ_CAR_BOX=<url>` (look only there),
  `TJ_CAR_PAIR=<code>` (pair without typing) and `TJ_CAR_PAIR=start` (show the code field), with
  `test-car-box.py`'s `slowPut` to watch Sending. The simulator app must be signed to run locally
  (`CODE_SIGN_IDENTITY=-`): built unsigned it has no Keychain entitlement and sign-in fails.
- `NSLocalNetworkUsageDescription` reworded to cover the car box; `NSBonjourServices` lists
  `_tboxdrop._tcp` (see Discovery below).

### Ordering and wants

Videos are handed to the background session all at once in rank order (the friendly pattern for
iOS); with one connection per host they start in practice in FIFO order, which isn't promised, so
the UI reports what the car actually holds. Wants are only served while the app is awake; the
car's own UI says so. Chaining one task per background wake was rejected: iOS delays relaunches of
background sessions more and more.

### Testing

- `CarSync` tests: plan rules, names, MP4 layout (tiny generated atom files), contract coding.
- `CarClient` against `scripts/test-car-box.py`, a stateful stub of the contract (in-memory files,
  pairing with a fixed code, 507/409/401 switches, early answer while draining the body). Separate
  from `test-http-server.py`, which serves media for PlayerCore and stays stateless.
- App tests (Xcode): `CarTitles` from fake records, tombstones written on delete and not on
  sign-out, events into `ProgressQueue`.
- End to end: the tinybox session's Mac-runnable box server with an iPhone simulator, then the
  real car (manual checklist).

## Risks / Trade-offs

- Background uploads to a hotspot client under Local Network privacy are unproven: test on a real
  iPhone first (task 5.1). Fallback: foreground uploads with a background-task extension.
- No resumable uploads: a 5 GB title needs ~19 min of unbroken link on 2.4 GHz; a stall over 120 s
  restarts it.
- `taskDescription` dedupe relies on `getAllTasks` returning tasks from earlier launches, which
  background sessions do once recreated with the same identifier.
- A server-side file move changes the Jellyfin id: the title is sent again and the old copy stays
  until Replace/clean up.

- Two video uploads at once break both ends: the box keeps one large upload and aborts the older,
  which the phone sees as a lost connection. Found end to end (`CarBoxServerTests`, 2026-12-18)
  when the test transfer sent videos side by side; the real background session has one connection
  per host, and the test transfer now sends one after another too.

- First car test (2026-12-18, 1.5.1 (28), measured on the box): ~96 KB/s against a 12 MB/s link.
  The phone sent every subtitle track (~40 per title, picture ones ~30 MB) one at a time over a
  foreground session before any video, and a tapped title waited behind them. Changed:
  - Downloads keep only the user's subtitle languages (`SubtitleLanguages`: the device's language
    list plus the Jellyfin profile's subtitle language, plus forced/default tracks), and older
    downloads are trimmed at the sync; the car mirrors the phone, so the car sync has no language
    logic of its own.
  - `CarPlan.uploads` is one list, title by title (a tapped title first), each title's poster and
    subtitles just before its video; no file waits on another to arrive.
  - Everything goes to the background: `CarUploadManager` has a large-file session (≥16 MB, one at
    a time, the box's rule) and a small-file session (4 at a time). Connection reuse isn't
    possible: the contract closes every connection.

- Second car test (1.5.1 (29)): the app said Sending, the box saw no request at all. In build 28
  too, every video went through the background session and none reached the box, while the
  foreground requests did. Likely cause: the background sessions were told not to use cellular,
  and in the car the phone's only internet is cellular (hotspot, or a CarPlay Wi-Fi without
  internet), so the background transfer service waited for an allowed network. Build 30 sends
  through ordinary sessions while the app is open and moves what's left to background sessions
  (any network allowed) when it leaves the foreground; Downloads shows the car's last answer.
  Confirmed in the car on build 30: 201s from the box, 36 MB/s while open, and the transfer went
  on with the phone locked for over two minutes. So the cellular restriction was the cause, and
  background uploads to the box work once it's lifted.

## Open Questions

- Discovery, settled in the car (2026-12-18): the iPhone's hotspot only broadcasts while its
  Settings page is open, so the box lives on the CarPlay unit's Wi-Fi (Carpodgo, PND_3766,
  192.168.43.0/24, box at 192.168.43.3), which the iPhone joins for wireless CarPlay. Safari on the
  phone reached the box's /v1/info there with CarPlay running: no client isolation. The hotspot is
  the fallback. The phone looks in turn: Bonjour `_tboxdrop._tcp` (`CarDiscovery.browse`, resolved
  to IPv4 by connecting), the hotspot addresses and the last one that answered, then a /24 probe of
  the Wi-Fi (`en0`) address (private ranges only, never the hotspot's), which covers PND_3766 when
  Bonjour doesn't cross it. `NSBonjourServices` lists `_tboxdrop._tcp`. `CarDiscovery` is in the
  CarSync package: the Mac test host (an unsigned debug app) isn't allowed to browse the local
  network, `swift test` from the terminal is.

- Whether a 45 s Wait in a background Shortcuts automation is honoured on the user's iOS version
  (manual check).
- Dolby Vision profile 5 originals on the box (untested on the box side); a car copy only if they
  fail.

## Contract v1.1 (copied from the tinybox design, phone-binding parts)

```text
== Contract v1 (HTTP/1.1, box port 8765) ==
- Discovery: probe http://172.20.10.{2..14}:8765/v1/info (2 s timeout each, parallel). No Bonjour.
- Auth: `Authorization: Bearer <token>` on every call except GET /v1/info, POST /v1/pair*, /local/*. Else 401.
- Every response: `Connection: close`.
- JSON: UTF-8, camelCase, request bodies ≤4 MB, unknown fields ignored. Errors: {"error":"<code>","message":"…"}.
- No wall-clock times anywhere.

Info and pairing (one phone)
- GET /v1/info → {"name":"Tbox","boxId":"…","apiVersion":1,"freeBytes":…,"reserveBytes":5368709120,"paired":true}
- POST /v1/pair/start → 202 {"expiresInMs":120000} only while Tinyfin Car is foreground; else 409 open_app.
- POST /v1/pair {"code":"123456","deviceName":"iPhone"} → 200 {"token":"<64 hex>"} | 403 bad_code | 410 code_expired; 3 wrong → 423 locked 10 min.
- A successful pair REPLACES any previous phone's token and catalog.

Catalog: PUT /v1/catalog → 204
{"serverId","userId","items":[{"itemId":"32 lowercase hex","kind":"movie|episode","title","year","series","season","episode",
 "runtimeMs","video":{"name":"video.mkv","size"},"subs":[{"name":"sub.3.eng.forced.srt","size","lang","forced","default"}],
 "poster":{"name":"poster.jpg","size"},"progressive":true,"resumeMs":0,"played":false}]}
- Items not in catalog are hidden; files stay until DELETEd.
- Resume while arriving: MP4/MKV when received ≥ size×resumeMs/runtimeMs + 10% size. TS never.
- Box position wins until a catalog arrives after that item's played event was acked.
- Posters JPEG ≤592×888. Missing sub language → `und`.

Files: path = <itemId>/<name>, ^[0-9a-f]{32}/[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ (name starts alphanumeric; tightened after v1.1), not ending .part; else 400 bad_path.
- GET /v1/files → {"files":[{"path","size","playing"}]} (finished only).
- PUT /v1/files/<path>, raw body, Content-Length required (411).
  Checks before body: auth, path, length, freeBytes − len ≥ reserve (507 full + freeBytes), same-size finished (200), playing (409).
  Early answers: box keeps reading/discarding to the end, then closes. 120 s read timeout ≥16 MB, 30 s small.
  fsync + rename when complete → 201. Short/timeout → .part deleted (unless playing).
  One PUT ≥16 MB at a time; newer aborts in-flight (incl. retry of same path = replace). Small PUTs always run.
- DELETE /v1/files/<path> → 204 | 404 | 409 playing. Aborts in-flight PUT of that path.

Box → phone
- GET /v1/want → {"itemIds":[…]} newest first.
- GET /v1/played → {"events":[{"seq","itemId","positionMs","durationMs","played"}]}; POST /v1/played/ack {"upToSeq"} → 204.
  played = last heartbeat ≥90% of catalog runtimeMs. Phone acks once durably stored; stamps its own receive time.

== Phone sync routine ==
probe → pair if needed → GET info + files → GET played → persist → ack → target set →
DELETEs (tombstones only; >50% of car videos needs foreground confirmation; serverId/userId mismatch → change nothing, foreground "Replace")
→ PUT catalog (resume merged) → posters/subs via ordinary foreground session (video waits if its subs didn't arrive)
→ GET want → enqueue background video uploads: want first, small-first within equal priority, only what fits
(freeBytes − reserve − already queued), dedupe by taskDescription = itemId+kind.
- 4xx/5xx final for a file; connection errors retry max 3.
- Want served only while awake: cancels running task unless >80% done.
- Phone probes each file (codec/bit depth/range/DV profile, moov position); progressive=false only for moov-at-end MP4.
- runtimeMs always set (RunTimeTicks/10000, else file duration).
- Intent retries probe every 2 s for ~15 s, then exits quietly. Shortcut: Bluetooth connects → Wait 45 s → Sync to Car.

User decisions: automatic sync; mirror by tombstone (explicit delete, or Downloads-for-you rotating out); never while
playing; sign-out/server switch never wipes the car; unsent titles playable from the box; subtitle styling doesn't
matter; syncing must never affect playback.

Not in v1: resumable uploads, Bonjour, HEAD, streaming from Jellyfin, ASS styling in copies, autoplay next, About sheet.
```

### Box v0.5 additions (from tinybox, 2026-12-17)

1. POST /v1/pair body ≤1 KB (else 400). JSON nesting depth ≤32 everywhere. The box takes at most 32
   concurrent connections: the phone keeps to a few (probe excepted, which hits other addresses).
2. 507 `full` can also arrive at the END of a PUT (disk filled mid-upload), after the box drained
   the body. Same handling as the up-front 507: final for that file, stop the queue, "Car box is full".
3. 201 only when the file was renamed into place. A PUT that lost to a newer PUT of the same path or
   to a DELETE ends with 400 `incomplete` (or a closed connection): final for that task.
4. GET /v1/want lists only itemIds in the current catalog.
5. Bonjour is live: `_tboxdrop._tcp`, instance "Tbox", port 8765, TXT `api=1`, `boxId=<32 hex>`.
   Not seen from a Mac on the user's home mesh Wi-Fi (unexplained), so the probes stay as fallbacks.
6. Re-pairing clears the previous phone's played events and box positions; seq stays monotonic.
7. `played` stays true while a watched title is rewatched; positions are only recorded once
   playback has really started.
8. POST /v1/played/ack clamps upToSeq to the box's current seq.
9. If the upload of the title being watched dies or is replaced, the box stops playback, shows
   "Sending stopped" and puts that itemId back at the front of /v1/want.

### Keep-alive (box Server.java as of 2026-12-18 19:24, replaces "Connection: close on everything")

- HTTP/1.1 keep-alive unless the request says `Connection: close`.
- Keep-alive only when the request body was read in full (or there was none). Every early answer
  (4xx, 507, "already here" 200 before the body) sends `Connection: close`, drains the rest of the
  body, then closes. A 201 after a full PUT body keeps the connection.
- A bad request line, too many headers, any 500 or a body cut mid-way: close. `/local` always closes.
- The box drops an idle kept-alive connection after 15 s. The phone copes as it is: an upload that
  hits a dropped connection retries (up to 3 times); a sync call that hits one ends that sync, and
  the next sync starts fresh.

### Contract v1.2: resume (agreed 2026-12-18; box owner: the "tinybox" desktop session)

- The box keeps a `.part` only for large uploads (≥16 MB) that end short, abort, time out, or are
  aborted by a newer large PUT. Small files always restart.
- GET /v1/files adds a top-level `"partial": [{"path","received","total"}]`; `"files"` is unchanged.
- Resume: PUT with `Content-Range: bytes S-(T-1)/T` and Content-Length = T−S. The box appends when
  the `.part` holds exactly S bytes of a T-byte file, and answers 201 at T; otherwise 409
  `{"error":"offset","received":N}` (N = 0 when T differs), with Connection: close.
- The 507 check counts T−S. "Already here" (200) means the final file is T bytes.
- A video PUT whose total isn't the catalog's video size: 409 `{"error":"size","expected":N}`.
- A PUT without Content-Range behaves as before. DELETE removes the `.part` too. At start-up the box
  drops `.part` files whose item isn't in the catalog or untouched for 7 days.

Phone side: the sync passes `partial` to `CarPlan`, which sets each upload's `offset`. Background
uploads can only send whole files, so `CarUploadManager` copies the rest to a slice in Caches
(`CarSlice`) and PUTs that; with no room for it, it sends the whole file. A connection error, a
move between foreground and background, or a tapped title asks the box for `partial` again and
resumes; a 409 offset restarts at the box's `received`.

The 0-byte PUTs seen in the car (box trace, 1.5.1 (30)): background tasks queued by build 29 (stuck
without cellular) outlived the update, pointing at files by absolute path; a task whose file can't
be read sends an empty body, and the box took it as the whole video, so nothing played. Now an app
opened on screen drops leftover tasks, the ledger keeps paths relative to Application Support, and
no task starts unless the file on disk is the planned size.

### Contract v1.3: catalog fields for "always something to watch" (agreed 2026-12-19, optional)

Per catalog item, each optional; the box falls back when absent:
- `addedAt` (number, epoch ms): when the download finished (`DownloadRecord.finished`, else when it
  was queued). Box fallback: the video file's mtime.
- `lastPlayedAt` (number, epoch ms): the download's last played date (phone, car via the phone, or
  Jellyfin). The box takes the later of its own and this.
- `seriesId` (string, episodes only): the Jellyfin series id. Box fallback: the series name.
- `seriesLastPlayedAt` (number, epoch ms, episodes only; added 2026-12-19, the user agreed in the
  tinybox session): when any episode of the series was last watched on any device, including
  episodes the phone already deleted. The phone asks Jellyfin for the series' most recently played
  episode (any, not only finished ones) at the 15-minute refresh, keeps the answers for series still
  downloaded (cleared at sign-out, never written after one), and sends the latest of that, its own
  episodes' dates and unsent viewing. The box uses it to order started shows and to count a show
  as started when its watched episodes are gone.
- `subs[].sdh` (boolean, sent only when true; added 2026-12-19, the user agreed in the tinybox
  session): the track is for the hard of hearing. From Jellyfin's `IsHearingImpaired`, or when the
  server leaves it unset, "SDH", "CC" or "hearing impaired" as whole words in the track's title.
  File names don't change, so nothing in the car is sent again. The box shows "English (SDH)".

The phone also changed for this:
- Sending order (`CarTitles.make`, `rank` = position): titles in progress, most recently watched
  first; then each series' next unwatched episode; then the rest, newest download first; ties by
  id. A title tapped on the car still goes first (`CarPlan`).
- At a sync, at most every 15 minutes, a finished download takes Jellyfin's position when
  Jellyfin's last-played date is newer and the phone has nothing unsent for it, so the car resumes
  where the user stopped on the TV or the Mac.
- Downloads rows say "Queued for car" for titles handed to the uploader while the car is there,
  and the Car section shows the Shortcuts tip.
