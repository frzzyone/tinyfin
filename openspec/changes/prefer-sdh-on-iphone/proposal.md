# Proposal

## Why

The user wants SDH subtitles on the iPhone whenever a film has them. Jellyfin has no such setting: it
picks by language and mode only. And a download starts with the track Jellyfin picked when it was
downloaded, whatever the user has set since.

## What Changes

- On the iPhone, when Jellyfin picks a normal subtitle track and there is an SDH one in the same
  language, playback starts on the SDH one. Streams and downloads alike.
- A download follows the subtitle language and mode in the user's Jellyfin profile, as of the last sync.
- A track that says SDH only in its title counts as SDH (Jellyfin's flag is false for those).

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `subtitles`: the iPhone starts on the SDH track.
- `iphone-downloads`: a download follows the profile's subtitle settings.

## Impact

- JellyfinKit: `SubtitleSelection.preferringSDH` and `offlineTrack`, `SubtitlePreferences`.
- App/Shared: `PlaybackController.prefersSDH`, `Downloads.playbackService`, `DownloadStore.subtitleMode`.
- The car's catalog marks tracks as SDH by their title too.
- The Mac and the Apple TV start on Jellyfin's pick, as before.
- Jellyfin doesn't say whether its pick is a choice the user made for that title, so a title switched
  to the normal track starts on SDH again next time.
