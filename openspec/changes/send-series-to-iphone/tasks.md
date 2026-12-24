# Tasks

- [x] 1.1 `JellyfinClient.allEpisodes(seriesId:)` (all seasons, in order, user data, missing left out); verify with a JellyfinKit test of the request
- [x] 1.2 `SendToPhone.seriesPicks` and a multi-title `setting`; verify with tests (watched E1–E3 → E4–E6; queued E4–E6 → E7–E9; E2 half watched → E2–E4; never started → E1–E3; on the phone skipped; all watched → E1–E3 again; all queued → empty)
- [x] 1.3 The Mac quick look: Download to phone for a series, Queued for phone in place of a note (no layout shift), pressing it un-queues; each press does what its label says, re-read when a quick look closes on the page; no button when the episodes can't be read; the Mac app builds and its tests pass
- [x] 1.5 The same button on the series page (one `SendSeriesButton` for both), re-reading the episodes on press; specials left out of the picks (test); the Mac app builds and its tests pass
- [x] 1.6 Marked watched since queued or since the download began (Jellyfin's last-played time after the queue stamp or the download's start): off the queue on the Mac (film, episode, series page) and at the phone's sync, and an unfinished download cancelled; one queued to watch again is kept; tests
- [ ] 1.4 Seen on the user's Mac against their server (the button needs a user whose iPhone has synced, so not on the shared demo server): press Download to phone on a series, it reads Queued for phone without the page moving, the iPhone downloads the next three at its next sync, and the button then offers Download to phone for the ones after
