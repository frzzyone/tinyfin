# Backlog

Things we know about and have chosen not to do yet. Each should become its own OpenSpec change
(`/opsx:new`) when picked up.

## Player UI (from the 2026-10-12 UX review)

- **Library polish.** Standard grid and list, no poster hover state, no year/rating overlay, a
  left-aligned details block. Functional, but the least finished-looking part of the app.

## Subtitles (from the 2026-10-12 subtitle-style change)

- **Picture subtitles need an extracted copy during transcodes.** The app draws the `.sup`
  Jellyfin extracted; a track it hasn't extracted is burnt in, since extracting on demand reads the
  whole file (a minute or more for a 4K remux). Seen 2026-10-14: a film whose `.sup` files exist
  without `.meta` files is re-extracted on every request, so it is always burnt in.
- **The first bar reading can step.** Bars encoded in the frames are applied after two looks (4 s);
  a dark opening shot can place the text high for 2 s before a brighter frame narrows the bars.
  Waiting for more agreeing looks, or easing the move, would hide it. Decide after seeing it.
- **Verification owed:** `openspec/changes/archive/2026-10-12-subtitle-style/manual-checklist.md` and `openspec/changes/archive/2026-10-13-browser-home/manual-checklist.md`.

## iPhone

- **From the production review (2026-10-13), not yet decided:** Dynamic Type for the
  browser text, PiP restore-to-app.
- **iPad** would want a layout closer to the Mac's; the phone layout only stretches today.
- **App Store** distribution: LGPL FFmpeg under code signing is unresolved; the app is for your own
  devices.

- **Car sync: resumable uploads.** A video that stops mid-way (the car turned off, a stall over
  120 s) is sent again from the start; a 5 GB film needs about 19 unbroken minutes on 2.4 GHz.
  The box would have to accept a `Content-Range` PUT onto its `.part`, and the phone to upload a
  slice of the file.
- **Car sync: Dolby Vision profile 5.** Untested on the box. If a real P5 original shows wrong
  colours there, ask Jellyfin for a car copy with the phone's profile minus the DOVI range types.
- **Car sync: pairing with no downloads.** The car section only shows inside the Downloads list,
  so a phone with nothing downloaded can't pair; there is also nothing to send.

## Apple TV

- **Holding a game controller's d-pad to scrub.** The remote's arrows do (`HoldScrub`); a controller's d-pad
  arrives through GameController and still only clicks.
- **Siri and system search** ("play Troy"), user profiles, server discovery: left out of the first version.

## Playback engine

- **Trim the HLS playlist before handing it to FFmpeg.** On a transcoded start FFmpeg fetches
  segment 0 to detect the format, which the server has to encode for nothing (~3 s of the ~5.5 s
  start). Rewriting the playlist to begin at the resume point would remove that, at the cost of
  owning playlist parsing. Declined for now; revisit if transcoded starts feel slow. Seen on
  2026-10-13 against a slow server: a quality switch spent 8 of its 17 s opening on segment 0.
- **AV1 transcodes, HEVC as the fallback.** Jellyfin only sends AV1 in fMP4 HLS segments, and
  our FFmpeg 7.1 neither seeks HLS with fMP4 segments nor reads AV1 from MPEG-TS. Needs FFmpeg 8.x
  (or an engine workaround for fMP4 seeks), fMP4 segments requested with `av1,hevc,h264`, and the
  MPEG-TS invariants (the 10 s offset, open and seek paths) rechecked with new fixtures. Gain:
  ~20–30% less bitrate for the same picture, mostly on the low presets.
- **Atmos fallback.** If E-AC-3 passthrough ever fails on some output, decode to multichannel PCM
  instead. One-line change, not needed until someone sees it fail.

## Tests

- **`testClocksStayInSync` fails on a Bluetooth output device.** It measures the audio renderer's
  clock against real time; Bluetooth adds ~0.2 s of latency and the clock lags accordingly. Either
  skip it when the default output is Bluetooth, or route the test engine to a null device.

## Verification still owed

The first change was archived with 15 of its 48 tasks unverified by a person (they need a screen,
speakers, or specific files). The list is in
`openspec/changes/archive/2026-10-12-add-macos-jellyfin-client/manual-checklist.md`. Anything that
fails there is a bug, not backlog.

## Engine

- **A speed change stops the clock for about 0.1 s** (`testSpeedChangeHasNoGap`, macOS, 2026-12-13;
  the clock, which sound and picture follow, was measured, not the sound itself). Unmodified engine:
  going 1×→1.5× the clock stops 124–142 ms in every run, and for about a second in 2 of 10 runs;
  going back to 1× it stops 84–89 ms in about half the runs. It starts about 6 ms after the change.
  During the stall the synchronizer's rate reads 1.5 on the engine's queue (0 for a moment from
  another thread, mid-change), audio is fed about 1.9 s ahead, the audio renderer reports enough data,
  and the engine stays `playing`: nothing of ours stops it. Setting only the rate (no re-anchor),
  `delaysRateChangeUntilHasSufficientMediaData = false` and the time-domain pitch algorithm gave the
  same stalls. FFWD fixed the same thing by playing its sound through `AVAudioEngine` with a
  time-pitch unit and making the picture follow it; that would replace our audio path.
- **A speed change can freeze the clock** (`testSpeedChangesTheClock`, about 1 run in 3 on macOS,
  red on CI since 2026-10-14). Going from 1.5× back to 1× leaves the clock stopped near 3.3 s of
  the 6 s fixture: first `rate=0` with audio fed only ~0.1 s ahead though 2.5 s is queued, then
  `rate=1` with the timebase at 0 and the audio renderer not ready for more. Setting only the
  rate (no re-anchor) and `delaysRateChangeUntilHasSufficientMediaData = false` were both tried
  on 2026-11-15; neither fixed it. Since 2026-11-30 the test expects that one assertion to fail
  (`XCTExpectFailure`, non-strict) so CI stays green; remove it with the fix.
