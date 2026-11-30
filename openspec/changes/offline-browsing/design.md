# Design

## Context

Every browsing page on the iPhone loads through `LibraryService` (implemented by `JellyfinClient`):
`HomeModel` (hero and rows, also each library tab's rows), `LibraryGridModel` (the grids and
Search, through `items(_:)`), `SeriesView`/`SeasonView` (`seasons`, `episodes`), `PhoneTabsView`
(`libraries`) and the detail sheet (`item(id:)`). Most call `model.client` directly.

Offline today is only "no network": `DownloadManager`'s path monitor sets `Downloads.isOnline`, Home
shows `PhoneOfflineNote` and the tabs jump to Downloads. With the network up and the server out of
reach, every request waits out `JellyfinClient`'s 30 s timeout and fails with
`JellyfinError.network`, and Home makes about ten of them at once.

Artwork is in `URLCache.shared` (256 MB on disk since 1.3.1), and Jellyfin sends tagged images as
immutable for a year. That turned out not to be enough: on iOS 27, `AsyncImage` still asks the
server about a cached image (the log says `cache_hit=true`, then the connection is refused), so
offline every poster was lost. `Artwork` now loads with `.returnCacheDataElseLoad`, which is safe
because every artwork URL carries the image's tag. Jellyfin answers `Vary: Accept`, so images
cached by `AsyncImage` (a different `Accept`) don't match: each poster needs one online viewing
after the update before it shows offline.

Downloads keep their own copy of each item with the phone's positions (`DownloadRecord.item.userData`,
updated by `Downloads.played`).

## Goals / Non-Goals

**Goals:** one place that saves and serves browsing answers, so the models and pages stay as they
are; no 30 s waits once the server is known to be out of reach; the Mac and Apple TV unchanged.

**Non-Goals:** caching anything the phone didn't ask for; showing cached pages while online (no
stale-while-revalidate); offline writes (Mark watched).

## Decisions

### A caching `LibraryService` in front of the client

`CachedLibrary` (App/Shared/Library) wraps the client and implements `LibraryService`. Each call
has a key (the call and its arguments; for `items` the `ItemQuery`'s fields). Online, it forwards
the call, saves the decoded answer as JSON under the key, and returns it. When the call fails with
`JellyfinError.network` or `URLError`, or while offline, it returns the saved answer for the key, or
throws `OfflineError.notSaved` ("Not available offline") when there is none. `markPlayed` is never
served from the cache (it throws offline); image URLs pass straight through.

`AppModel` holds one (iPhone only) as `library`, built for the signed-in server and user, and the
iPhone's pages ask it instead of `model.client`. Shared views take it through `model.library`, which
on the Mac and Apple TV is the client itself.

Files live in `Library/Caches/OfflineLibrary/<SHA-256 of server URL and user id>/`, one per key,
named by its SHA-256 (CryptoKit, part of the SDK). iOS may purge Caches under pressure; that only loses offline pages,
never downloads. Sign-out deletes the folder.

Alternatives: `URLCache` for the API too (Jellyfin's API answers carry no cache headers, so every
request would need its own policy to fall back on a stale answer, and its contents can't be
searched); a database (more code than a folder of JSON files for a few hundred answers).

### One reachability state, probed briefly

`ServerReachability` (observable, main actor) has `isOffline`. It turns offline when any library
call fails with a network error, or the path monitor reports no network. It turns back online
only after a probe succeeds: `GET /System/Info/Public` with a 4 s timeout, run when the path
changes, when the app comes back to the foreground, on pull-to-refresh and Try again, and every
60 s while offline and in the foreground. Going online reloads Home and the library list and runs
the downloads sync, as coming back does today.

At launch the probe runs before Home loads, so an unreachable server costs at most its 4 s and
Home then comes from the cache at once; on a reachable server it answers in milliseconds. A server
that drops out later costs one call's timeout, after which every page is answered from the cache.

`Downloads.isOnline` stays the network flag the downloads use (Wi-Fi rules); the browsing pages
read `ServerReachability.isOffline` instead.

### Downloaded rows and dimming from the download records

`OfflineHome` builds the two rows from `Downloads.records` (done only):
- Continue watching: films and episodes with a position and not played, latest played first.
- Next up: per series, the lowest season/episode that isn't played, among the downloaded episodes of
  a series with at least one played or started episode, latest played first.
`HomeModel` fills its Continue watching and Next up rows (and the hero) with them when offline;
the saved rows follow. A row never loaded is left out offline rather than shown as an error, so a
page never opened says Not available offline once (its grid).
Cached items that are also downloaded show the record's `userData`, so positions watched offline
are right.

`ItemCard` reads `isOffline` and `Downloads.record(id)?.isDone` (for a series: any done record with
that `seriesId`) and dims with a Not downloaded line. The detail sheet already hides Play offline
for a title that isn't downloaded; Mark watched and Download are hidden instead of disabled.

### Search over the saved answers

Offline, `items(_:)` with a `searchTerm` doesn't look up a key: it reads every saved answer's items
plus the download records' items, de-duplicates by id, and keeps those whose name matches
(`range(of:options: [.caseInsensitive, .diacriticInsensitive])`), sorted by name. A few hundred
small files read on each keystroke, after the existing 250 ms debounce, is cheap enough.
ponytail: reads every file per search; keep an in-memory index if it shows up in a profile.

## Risks / Trade-offs

- [Random rows (Short tonight, the decade, a genre) are frozen at their last answer] → acceptable;
  offline they say what was there last.
- [A saved answer's progress is out of date] → downloads overlay their own positions; other titles
  can't play offline anyway.
- [iOS purges Caches] → offline pages are a convenience; the downloads are in Application Support.
- [A server reachable but slow looks offline after one timeout] → it comes back on the next probe
  (60 s, or Try again); the probe's 4 s is generous for a home server.
- [Disk use] → bounded by what the user browsed; answers are small JSON (a 60-item page is tens of
  KB). No cap; sign-out clears it.

## Migration Plan

None: the cache starts empty and fills as the user browses after updating. The first offline
session after the update only has what was browsed since.
