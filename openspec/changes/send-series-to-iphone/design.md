# Design

## Context

The Mac queues titles for the iPhone in Jellyfin's display preferences (`SendToPhone`: `item.<id>`
keys); the phone downloads them at its sync and marks `have.<id>`. A series' quick look shows the
series item only.

## Decisions

- **The next three** (`SendToPhone.seriesPicks`, pure): from the series' episodes in order with the
  user's data, take episodes in progress (position > 0, not played) first, then the unwatched
  episodes after the last played one; skip those queued or on the phone; three at most. It is the
  same idea as Jellyfin's Next up, decided on the Mac so it also works for a series never started
  (from its first episode) and moves on past what is already queued.
- **The episodes**: one request, `/Shows/{id}/Episodes` for the user, missing episodes left out,
  with user data (`JellyfinClient.allEpisodes(seriesId:)`).
- **One write** for the three (`SendToPhone.setting(_ ids:queued:in:)`), read just before writing,
  as for one title.
- The button reads "Download next 3 to iPhone"; after a press the quick look shows "Queued S1 E4,
  E5, E6 for iPhone". With nothing left: "Up to date on iPhone", disabled.

## Risks / Trade-offs

- The phone's downloads are not budgeted for titles the user (or the Mac) asked for; the phone's
  free-space floor still stops it. Three at a time keeps a long show from filling it.
