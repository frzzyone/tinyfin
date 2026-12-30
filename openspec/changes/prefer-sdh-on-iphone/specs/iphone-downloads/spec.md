## ADDED Requirements

### Requirement: Downloads follow the subtitle settings
A download SHALL start with the subtitle track that the language and mode in the user's Jellyfin
profile call for among its tracks, as of the last sync, connected or not. Before the settings are
known, it SHALL start with the track the server picked when it was downloaded.

#### Scenario: Settings changed after the download
- **WHEN** a film was downloaded with subtitles off, the user sets English and Always in Jellyfin, the
  phone syncs, and the film is played with no connection
- **THEN** it starts with its English subtitles, the SDH track when it has one
