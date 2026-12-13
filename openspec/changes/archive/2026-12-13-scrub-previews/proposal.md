# Proposal

## Why

Scrubbing shows only a time, so finding a scene means seeking, looking, and seeking again; every
Jellyfin client that has scrub previews makes this one drag. Jellyfin (10.9 and later) already renders
the pictures for it ("trickplay": sheets of small stills, one every 10 s by default), so the app only
has to show them. Listed in BACKLOG.md as "Scrub previews". The way previews keep up with a fast drag
borrows from FFWD's notes (newest request wins, nothing queued behind it).

## What Changes

- While the user scrubs (the Mac's seek bar or trackpad swipe, the iPhone's slider or sideways swipe,
  the Apple TV's swipe on the touch surface), a still of the target time shows above the bar or the
  time indicator, when the server has trickplay pictures for the title.
- Without trickplay (the library has it off, or the server is older) and for downloads, scrubbing
  works as today: the time only.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `media-playback`: scrubbing shows a picture of the target time when the server has one.

## Impact

- JellyfinKit: the item's `Trickplay` field, which still holds a given time, and the request for one sheet.
- The shared player: a preview loader per playback; the three players' scrub UIs.
- No settings, no new dependencies. Sheets come over the existing authenticated client.
