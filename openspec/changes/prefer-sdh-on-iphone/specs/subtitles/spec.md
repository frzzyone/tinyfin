## ADDED Requirements

### Requirement: SDH subtitles first on the iPhone
On the iPhone, when the subtitle track the server recommends is neither forced nor SDH and there is an
SDH track in the same language, playback SHALL start with the SDH track, but never with a picture track
in place of a text one. The swap SHALL NOT be reported to the server as the user's choice.

#### Scenario: SDH on the iPhone
- **WHEN** the server recommends the English track of a film that also has an "English SDH" track
- **THEN** playback on the iPhone starts with the SDH track, and the user can still pick the other

#### Scenario: No SDH in the language
- **WHEN** the server recommends the English track and the only SDH track is Spanish
- **THEN** the English track is selected

#### Scenario: On to the television
- **WHEN** a film started with SDH on the iPhone, the user choosing no track, is resumed on the Apple TV
- **THEN** it starts there with the track the server recommends
