## ADDED Requirements

### Requirement: Scrub previews
While the user scrubs, on any device, the player SHALL show a still of the target time above the seek bar or
the scrub time, taken from the server's trickplay pictures for the playing version of the title. A still
SHALL follow the latest target: when the user moves faster than pictures arrive, the player SHALL load the
picture for where the user is now, not every place passed on the way. A title with no trickplay pictures, a
download, or a picture that fails to load SHALL scrub with the time only, as before.

#### Scenario: Drag across a film with trickplay
- **WHEN** the server has trickplay pictures for the film and the user drags the Mac's seek bar to 1:10:00
- **THEN** a still from about 1:10:00 shows above the knob while dragging, and goes away on release

#### Scenario: Fast drag
- **WHEN** the user sweeps across the bar faster than pictures load
- **THEN** the next picture loaded is the one for the current position, and the ones passed on the way are not loaded

#### Scenario: No trickplay
- **WHEN** the library has trickplay turned off, or the title plays from a download
- **THEN** scrubbing shows the time only, and nothing is requested from the server for previews
