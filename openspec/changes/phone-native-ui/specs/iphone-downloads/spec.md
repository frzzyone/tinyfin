## MODIFIED Requirements

### Requirement: Download a film or an episode
The iPhone app SHALL offer Download for every film and episode, on its detail sheet, on its row in a season
and on touch and hold, showing its progress during, and a downloaded mark after. Tapping a download in
progress SHALL offer to cancel it; tapping a downloaded one SHALL offer to delete it.

#### Scenario: Download from the detail sheet
- **WHEN** the user opens a film's sheet and taps Download
- **THEN** the button shows the download's progress, and once complete it shows Downloaded

#### Scenario: Cancel a download
- **WHEN** the user taps a download that is halfway and confirms Cancel
- **THEN** the transfer stops, the partial file is removed and the button offers Download again
