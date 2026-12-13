# Spec Delta

## MODIFIED Requirements

### Requirement: Series navigation
The app SHALL show a TV series on one page: a header with its backdrop, title, facts, overview, Resume
or Play for the next-up episode (labelled with its season and episode) and Mark watched, then a row of
season pills, then the picked season's episodes in episode order. Specials SHALL come after the
numbered seasons, and a fully watched season's pill SHALL carry a watched mark. After playback or a
change of watched state, the page SHALL show the new progress and next-up episode.

#### Scenario: Browse to an episode
- **WHEN** the user opens a series and picks Season 2 in the pills
- **THEN** Season 2's episodes replace Season 1's on the same page, in order, with their numbers, titles and watched marks

#### Scenario: Resume from the series
- **WHEN** the user stopped at 30 min into S2 E4 and opens the series
- **THEN** the header offers Resume S2 E4, and it resumes that episode where it stopped

#### Scenario: Back from an episode
- **WHEN** the user plays S2 E4 to the end from the series page and returns to it
- **THEN** E4 shows its watched mark and the header offers Play S2 E5

## ADDED Requirements

### Requirement: Episode rows
Each episode on the series page SHALL show its still (16:9) with a progress bar when partly watched,
its number and title, its runtime or the time left when partly watched, the first two lines of its
overview, and a watched mark. Selecting an episode SHALL open its details; a play control on the still
SHALL play it at once, resuming where it stopped.

#### Scenario: A partly watched episode
- **WHEN** the user stopped 28 min into a 48 min episode
- **THEN** its row shows a progress bar on the still and "20 min left"

#### Scenario: Play from the still
- **WHEN** the user activates the play control on that episode's still
- **THEN** it resumes at 28 min without opening its details

#### Scenario: Open an episode's details
- **WHEN** the user selects an episode's row elsewhere than the play control
- **THEN** its details open with Play, Mark watched and its full overview

### Requirement: Series page opens on next up
The series page SHALL open with the season of the user's next-up episode picked and that episode in
view; with no next-up episode it SHALL open on the first season, at the top. A failure to learn the
next-up episode SHALL NOT keep the seasons and episodes from showing.

#### Scenario: Deep into a long season
- **WHEN** the user's next-up episode is S3 E14 of a 22-episode season
- **THEN** the page opens on Season 3 with episode 14 in view

#### Scenario: Never started
- **WHEN** the user opens a series they have not watched
- **THEN** the page opens on Season 1 at the top and offers Play S1 E1
