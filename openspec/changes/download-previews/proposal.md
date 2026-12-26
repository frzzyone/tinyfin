# Proposal

## Why

Scrubbing a stream shows a still of the target; scrubbing a download shows only the time, though the
film is on the phone. The user expects a local file to be the easier one to scrub.

## What Changes

- A download saves the server's trickplay sheets beside the film (about 1 MB for each 16 minutes),
  on Wi-Fi only, like its poster and subtitles. Downloads already on the phone get theirs at a sync.
- The player shows them while scrubbing a download, with no connection.
- A title the server has no trickplay for scrubs with the time only, as before.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `media-playback`: "Scrub previews" covers downloads.

## Impact

- App/Shared/Downloads: `fetchPreviews`, `fetchMissingPreviews`, `LocalPlaybackService.trickplaySheet`.
- JellyfinKit: a sheet's address, `TrickplayInfo.sheetCount`.
- The car box is not sent the sheets.
