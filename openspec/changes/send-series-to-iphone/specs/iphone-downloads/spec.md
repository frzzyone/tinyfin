# Spec Delta

## MODIFIED Requirements

### Requirement: Download to iPhone from the Mac
The Mac app SHALL offer Download to iPhone in a film's or episode's quick look once an iPhone signed
in to the same user on the same server has synced its downloads. Pressing it SHALL queue the title
and show Queued for iPhone; pressing that SHALL take it off the queue. The queue SHALL be kept only
on the user's Jellyfin server, per user, and SHALL NOT appear in the server's library or in other
clients. A series is covered by "Download a series' next episodes from the Mac".

#### Scenario: Queue a film on the Mac
- **WHEN** the user opens a film's quick look on the Mac and presses Download to iPhone
- **THEN** the button reads Queued for iPhone, and still does when the quick look is opened again

#### Scenario: Change of mind
- **WHEN** the user presses Queued for iPhone
- **THEN** the title leaves the queue and the button offers Download to iPhone again

#### Scenario: Already on the iPhone
- **WHEN** the user opens the quick look of a film the phone was downloading or holding at its last sync
- **THEN** it shows On iPhone, disabled, instead of Download to iPhone

#### Scenario: No iPhone
- **WHEN** a user who has never signed in to Tinyfin on an iPhone opens a quick look on the Mac
- **THEN** there is no Download to iPhone

#### Scenario: Not a film or an episode
- **WHEN** the user opens the quick look of something that isn't a film, an episode or a series
- **THEN** there is no Download to iPhone

## ADDED Requirements

### Requirement: Download a series' next episodes from the Mac
A series' quick look on the Mac SHALL offer Download next 3 to iPhone (once an iPhone of the same
user has synced). Pressing it SHALL queue the series' next three episodes not watched, not on the
iPhone and not already queued: an episode in progress first, then the unwatched episodes after the
last watched one, in order. It SHALL say which it queued, and read Up to date on iPhone, disabled,
when none is left.

#### Scenario: A series
- **WHEN** the user has watched S1E1–E3 of a series and presses Download next 3 to iPhone in its quick look
- **THEN** S1E4, S1E5 and S1E6 are queued for the iPhone, and pressing again queues S1E7–E9

#### Scenario: A series in progress
- **WHEN** S2E2 is half watched and the user presses Download next 3 to iPhone
- **THEN** S2E2, S2E3 and S2E4 are queued

#### Scenario: Nothing left
- **WHEN** every unwatched episode of the series is already on the iPhone or queued
- **THEN** the button reads Up to date on iPhone and can't be pressed
