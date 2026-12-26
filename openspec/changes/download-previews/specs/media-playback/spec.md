# Spec Delta

## MODIFIED Requirements

### Requirement: Scrub previews
While the user scrubs, on any device, the player SHALL show a still of the target time above the seek bar or
the scrub time, taken from the server's trickplay pictures for the playing version of the title. A still
SHALL follow the latest target: when the user moves faster than pictures arrive, the player SHALL load the
picture for where the user is now, not every place passed on the way. A download
SHALL keep these pictures on the phone. Without a picture, scrubbing SHALL show the time only.

#### Scenario: Drag across a film with trickplay
- **WHEN** the server has trickplay pictures for the film and the user drags the Mac's seek bar to 1:10:00
- **THEN** a still from about 1:10:00 shows above the knob while dragging, and goes away on release

#### Scenario: Fast drag
- **WHEN** the user sweeps across the bar faster than pictures load
- **THEN** the next picture loaded is the one for the current position, and the ones passed on the way are not loaded

#### Scenario: No trickplay
- **WHEN** the library has trickplay turned off
- **THEN** scrubbing shows the time only, and nothing is requested from the server for previews

#### Scenario: Scrub a download offline
- **WHEN** the user drags the seek bar of a downloaded film with no connection
- **THEN** a still of the target time shows as it does for a stream

#### Scenario: Downloaded before previews were kept
- **WHEN** the phone syncs on Wi-Fi holding a film without its pictures, and the server has them
- **THEN** they are fetched, and the film itself is not downloaded again
