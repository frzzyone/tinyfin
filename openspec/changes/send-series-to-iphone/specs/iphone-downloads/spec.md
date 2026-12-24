# Spec Delta

## MODIFIED Requirements

### Requirement: Download to iPhone from the Mac
The Mac app SHALL offer Download to phone in a film's or episode's quick look once an iPhone signed
in to the same user on the same server has synced its downloads. Pressing it SHALL queue the title
and show Queued for phone; pressing that SHALL take it off the queue. The queue SHALL be kept only
on the user's Jellyfin server, per user, and SHALL NOT appear in the server's library or in other
clients. A series is covered by "Download a series' next episodes from the Mac".

#### Scenario: Queue a film on the Mac
- **WHEN** the user opens a film's quick look on the Mac and presses Download to phone
- **THEN** the button reads Queued for phone, and still does when the quick look is opened again

#### Scenario: Change of mind
- **WHEN** the user presses Queued for phone
- **THEN** the title leaves the queue and the button offers Download to phone again

#### Scenario: Already on the iPhone
- **WHEN** the user opens the quick look of a film the phone was downloading or holding at its last sync
- **THEN** it shows On phone, disabled, instead of Download to phone

#### Scenario: No iPhone
- **WHEN** a user who has never signed in to Tinyfin on an iPhone opens a quick look on the Mac
- **THEN** there is no Download to phone

#### Scenario: Not a film or an episode
- **WHEN** the user opens the quick look of something that isn't a film, an episode or a series
- **THEN** there is no Download to phone

### Requirement: The iPhone takes what the Mac sent
Whenever its downloads sync, the iPhone app SHALL download each queued title as if the user had
tapped Download on the phone, with the same copies, Wi-Fi rule and Downloads tab entry, and SHALL
take it off the queue. A title already on the phone, or no longer on the server, SHALL leave the
queue without a download. A title SHALL stay queued while the phone cannot reach the server.

#### Scenario: Picked up when the phone opens
- **WHEN** the user queues a film on the Mac and later opens Tinyfin on the iPhone on Wi-Fi
- **THEN** the film appears in Downloads as downloading, and the Mac's quick look shows On phone

#### Scenario: Phone on cellular
- **WHEN** the phone syncs on cellular with a film queued
- **THEN** the film appears in Downloads as Waiting for Wi-Fi and downloads once the phone joins Wi-Fi

#### Scenario: Already downloaded
- **WHEN** the Mac queues an episode the phone already holds
- **THEN** the phone takes it off the queue and keeps its one copy

#### Scenario: Watched since it was queued
- **WHEN** the user marks a queued title watched before the phone takes it
- **THEN** it leaves the queue and is not downloaded; one queued after it was watched (to watch again) still downloads

#### Scenario: Watched while downloading
- **WHEN** a download on the phone has not finished and the title is marked watched (on any device)
- **THEN** the download is cancelled at the next sync; a finished download stays

#### Scenario: Server out of reach
- **WHEN** the phone syncs with no connection to the server
- **THEN** the queue is unchanged, and the title is taken at the next sync that reaches the server

## ADDED Requirements

### Requirement: Download a series' next episodes from the Mac
A series' page and quick look on the Mac SHALL offer Download to phone once an iPhone of the same
user has synced, behaving like a film's: pressing it SHALL queue the next three episodes not
watched, not on the phone and not queued (in progress first, then after the last watched, then any
before it; specials only if there is nothing else; the first ones when all are watched) and read
Queued for phone; pressing that SHALL take them off the queue.

#### Scenario: A series
- **WHEN** the user has watched S1E1–E3 of a series and presses Download to phone
- **THEN** S1E4, S1E5 and S1E6 are queued, the button reads Queued for phone in place, and the page does not move

#### Scenario: Change of mind on a series
- **WHEN** the user presses Queued for phone on a series
- **THEN** its queued episodes leave the queue and the button reads Download to phone again

#### Scenario: The phone took them
- **WHEN** the phone has downloaded S1E4–E6 and the user opens the series again
- **THEN** the button reads Download to phone, and pressing it queues S1E7–E9

#### Scenario: A series in progress
- **WHEN** S2E2 is half watched and the user presses Download to phone
- **THEN** S2E2, S2E3 and S2E4 are queued

#### Scenario: On the series page
- **WHEN** the user clicks a series on the Mac and its page opens
- **THEN** Download to phone sits next to Mark watched and does the same as in the quick look

#### Scenario: Specials
- **WHEN** a series never watched has specials, which Jellyfin lists before season 1
- **THEN** Download to phone queues S1E1, S1E2 and S1E3, not the specials

#### Scenario: All watched
- **WHEN** every episode of the series is watched and the user presses Download to phone
- **THEN** S1E1, S1E2 and S1E3 are queued

#### Scenario: All on the phone
- **WHEN** every episode the button would pick is already on the phone
- **THEN** it reads On phone and can't be pressed, as for a film

#### Scenario: Watched out of order
- **WHEN** the finale is watched but S1E4–E9 are not, and the user presses Download to phone
- **THEN** S1E4, S1E5 and S1E6 are queued
