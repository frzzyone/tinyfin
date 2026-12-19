# Tasks

- [x] 1.1 `JellyfinClient.allEpisodes(seriesId:)` (all seasons, in order, user data, missing left out); verify with a JellyfinKit test of the request
- [x] 1.2 `SendToPhone.seriesPicks` and a multi-title `setting`; verify with tests (watched E1–E3 → E4–E6; queued E4–E6 → E7–E9; E2 half watched → E2–E4; never started → E1–E3; on the phone skipped; nothing left → empty)
- [x] 1.3 The Mac quick look: Download next 3 to iPhone for a series, the "Queued …" note, Up to date on iPhone; the Mac app builds and its tests pass
- [ ] 1.4 Seen on the user's Mac against their server (the button needs a user whose iPhone has synced, so not on the shared demo server): press it on a series, the note names three episodes, the iPhone downloads them at its next sync
