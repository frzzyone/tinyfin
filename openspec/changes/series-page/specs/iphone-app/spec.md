# Spec Delta

## MODIFIED Requirements

### Requirement: Browsing on iPhone
The app SHALL offer Home, one tab per video library (named after it), Search and Downloads, with Home showing the resume hero and the
same rows as the Mac app, each row scrolling sideways. Tapping a title SHALL open a detail sheet with
its facts, overview, progress, Resume or Play, Start over, Mark watched and Download; a series' sheet
SHALL be its series page, and an episode tapped there SHALL open its details inside the sheet, with
Back returning to the series.

#### Scenario: Resume from Home
- **WHEN** the user opens the app with a film half watched
- **THEN** the hero shows that film with its time left, and tapping Resume starts it where it stopped

#### Scenario: Detail sheet
- **WHEN** the user taps a poster in a row
- **THEN** a sheet rises with the title's details and actions, and swiping it down returns to the row

#### Scenario: Series sheet
- **WHEN** the user taps a series' poster, then an episode in its list
- **THEN** the sheet shows the series' seasons and episodes straight away, then that episode's details, and Back returns to the series where it was
