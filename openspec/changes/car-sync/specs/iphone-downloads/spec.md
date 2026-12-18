# Spec Delta

## ADDED Requirements

### Requirement: Subtitles in the user's languages
A download SHALL bring only the subtitle tracks in the user's languages: the languages of the
device (its language list) and the subtitle language in the user's Jellyfin profile, plus any
track the file marks forced or default. There SHALL be no setting for it. Downloads made before
this, or holding a language the user no longer has, SHALL keep only those tracks: the others'
files are deleted at the next sync.

#### Scenario: A remux with forty subtitle languages
- **WHEN** a user whose iPhone is set to Vietnamese and English downloads a copy of a film with forty subtitle tracks
- **THEN** only the Vietnamese and English tracks, and any forced track, are fetched with it

#### Scenario: Jellyfin's subtitle language
- **WHEN** the user's Jellyfin profile sets German subtitles and the iPhone is in English
- **THEN** German and English tracks are fetched

#### Scenario: An older download
- **WHEN** a download from before holds subtitle files in twelve languages
- **THEN** after the next sync only the user's languages remain on the phone, and the car loses the others too
