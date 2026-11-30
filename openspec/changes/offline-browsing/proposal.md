# Proposal

## Why

Away from home (on a plane, or on cellular with a server only reachable at home), the iPhone app
shows "You're offline" and jumps to the Downloads tab: the library the user knows disappears, and
what is on the phone is a flat list. The phone has already seen most of that library; it should
keep it browsable and make plain what can play.

## What Changes

- When the server can't be reached (no network, or the network is up and the server doesn't
  answer), the iPhone app switches to offline browsing by itself, and back when the server answers
  again. No toggle, no setting.
- Offline, Home, the library tabs, series and seasons show what the phone last loaded from the
  server, with the posters it already has. Search finds titles among them.
- Downloaded titles play as now; every other title is dimmed and marked Not downloaded, and its
  detail sheet opens with Play hidden, as today.
- Offline, Home leads with rows built from the downloads: Continue watching (downloads in progress,
  with the phone's own positions) and Next up (the next downloaded episode of each series), then
  the rows it last loaded.
- A note at the top of Home says the app is offline and showing what it last loaded, with Try
  again.
- **BREAKING (behaviour):** opening the app with no connection lands on Home (with its downloaded
  rows) instead of the Downloads tab.
- Out of scope: the Mac and Apple TV apps (they play nothing without the server), marking watched
  offline, browsing pages the phone never loaded, and downloading anything ahead of time for
  browsing (no metadata or poster prefetch).

## Capabilities

### New Capabilities

- `iphone-offline-browsing`: browsing the library on the iPhone from what it last loaded while the
  server is out of reach, how that state is entered and left, and what plays.

### Modified Capabilities

- `iphone-downloads`: "Open without a connection" now opens on Home with its downloaded rows rather
  than on the Downloads tab.

## Impact

- App/Shared/Library: a cache in front of `LibraryService` (the browsing calls) that saves each
  answer on the phone and serves it when the server can't be reached; a reachability state the
  iPhone views read.
- App/Shared/Views and App/iOS: the iPhone's Home, library tabs, search, series and season pages
  load through it; cards show Not downloaded offline; Home's offline note and downloaded rows.
- Downloads: rows built from download records (positions already kept on the phone).
- Sign-out deletes the cache. No new dependency, no settings, nothing leaves the phone.
