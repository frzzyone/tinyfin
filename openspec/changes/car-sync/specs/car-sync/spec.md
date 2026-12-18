# Spec Delta

## Purpose
Keeping the car box's library in step with the iPhone's downloads over the iPhone's Personal
Hotspot: finding and pairing the box, what is sent and removed and in which order, what comes back
from the car, when syncs run, and what the user sees.

## ADDED Requirements

### Requirement: Find the car box
The iPhone app SHALL look for the car box in turn: by Bonjour (`_tboxdrop._tcp`); then by asking
each hotspot address 172.20.10.2 to 172.20.10.14, and the last address the box answered on, for
its info on port 8765; then by asking every other address of the Wi-Fi network the phone is on.
Each step gives the box about 2 s and asks its addresses in parallel. A box keeps its pairing on
any network. Finding no box SHALL NOT be an error the user sees; the Downloads tab shows Waiting
for car.

#### Scenario: Box on the hotspot
- **WHEN** the box has joined the iPhone's hotspot and the app syncs
- **THEN** the app finds it within a few seconds, whichever hotspot address it was given

#### Scenario: Box on the CarPlay unit's Wi-Fi
- **WHEN** the iPhone is on the car's CarPlay Wi-Fi for wireless CarPlay and the box has joined the same network
- **THEN** the app finds the box there, by Bonjour or by asking the network's addresses, without the hotspot

#### Scenario: Box on the home Wi-Fi
- **WHEN** the car is parked at home with the box on the home Wi-Fi, and the phone is on the same network
- **THEN** the app finds the box by Bonjour, or by asking the network's addresses if Bonjour is blocked, and syncs with the same pairing

#### Scenario: No box
- **WHEN** no box answers
- **THEN** the sync ends quietly and every title not yet in the car shows Waiting for car

### Requirement: Pair once with a code
The first time the app finds an unpaired box, it SHALL offer pairing in the foreground: it asks
the box to start pairing, and the user types the 6-digit code shown on the car screen. The token
SHALL be kept in the Keychain under the box's id. There SHALL be no settings screen for it.

#### Scenario: First pairing
- **WHEN** the user opens the app with the new box on the hotspot and Tinyfin Car open on the car screen
- **THEN** the app asks for the code shown on the car, and after a right code the first sync starts

### Requirement: Pairing problems are explained
If the box answers that Tinyfin Car isn't open, the app SHALL say "Open Tinyfin Car on the car
screen". A wrong code SHALL let the user try again, and a locked box SHALL say that pairing is
locked for a while. A sync outside the foreground SHALL NOT pair; it reports that the car needs
pairing and stops.

#### Scenario: Car app closed
- **WHEN** the user starts pairing while Tinyfin Car isn't open on the car screen
- **THEN** the app says "Open Tinyfin Car on the car screen"

#### Scenario: Unpaired box from the intent
- **WHEN** the Sync to Car intent finds a box it isn't paired with
- **THEN** it stops without prompting, and the next foreground opening offers pairing

### Requirement: Pair again when the box changes or refuses
A box answering with a different id than the paired one SHALL be treated as a new box, and a box
answering 401 to the token SHALL end the sync; in both cases the next foreground opening SHALL
offer pairing, and the old token SHALL NOT be used again.

#### Scenario: Box replaced
- **WHEN** a box with a different id answers
- **THEN** the app treats it as a new box and offers pairing again

#### Scenario: Token rejected
- **WHEN** the box answers 401 to the paired token
- **THEN** the sync stops and the next foreground opening offers pairing

### Requirement: The car holds what the phone's downloads hold
Each sync SHALL send the car a catalog of every finished download on the phone (title, year,
series, season and episode, runtime, resume position and played state, and its files with sizes),
and SHALL send the files the car doesn't have yet. Videos SHALL go as they are on the phone. A
download's runtime SHALL always be given, from Jellyfin or else from the file itself.

#### Scenario: New download
- **WHEN** a film finishes downloading on the phone and the phone next syncs with the car
- **THEN** the car lists it and receives its files

#### Scenario: Already in the car
- **WHEN** the car already holds a file of the same name and size
- **THEN** it is not sent again

### Requirement: Files in the car are named by Jellyfin id
Each file SHALL be stored in the car under the title's Jellyfin id as `video.<ext>`, `poster.jpg`,
or `sub.<index>.<lang>[.forced][.default].srt|.sup`, with `und` for a track with no language.

#### Scenario: Forced English subtitle
- **WHEN** a download has a forced English SRT track at index 3
- **THEN** it is sent as `<itemId>/sub.3.eng.forced.srt`

### Requirement: Everything sends in the background, title by title
Every file SHALL be sent in background uploads that carry on while the app is suspended or the
phone is locked, title by title: a title's poster and subtitles are queued just before its video.
Small files (under 16 MB) SHALL go several at a time, large ones one at a time. The car gets the
subtitle files the phone holds, no more.

#### Scenario: Locked phone
- **WHEN** the user locks the phone during a sync
- **THEN** the queued posters, subtitles and videos keep sending

#### Scenario: A title's files
- **WHEN** a title with a poster and two subtitle files is sent
- **THEN** its poster and subtitles are queued just before its video, not behind other titles' videos

### Requirement: Sending order
Titles SHALL be sent in this order: titles tapped Play on the car first (newest first), then titles
in progress (most recently watched first, wherever they were watched), then the next unwatched
episode of each series, then the rest, newest download first.

#### Scenario: Watch order
- **WHEN** the phone holds a film watched halfway yesterday, a series' next episode and a film downloaded this morning, none in the car
- **THEN** the half-watched film goes first, then the episode, then the new film

### Requirement: Resume where the user stopped anywhere
The catalog's resume position SHALL follow the user's latest viewing on any device: at a sync, a
download SHALL take Jellyfin's position when Jellyfin's is newer and the phone has none waiting to
be sent. Each title SHALL tell the car when it was downloaded and last watched, and its series.

#### Scenario: Watched on the TV
- **WHEN** the user watched a downloaded film on the Apple TV last night and gets in the car
- **THEN** after the phone's next sync the car resumes it where the TV stopped

### Requirement: Only what fits, once, with limited retries
A sync SHALL hand over only what fits in the car's free space less its reserve and less what is
already queued, and SHALL NOT queue a title twice. A 4xx or 5xx answer SHALL end that file's
attempt for this sync; only a lost connection retries, up to 3 times. The car answering that it is
full, before or after receiving a file, SHALL stop the queue and show "Car box is full".

#### Scenario: Car nearly full
- **WHEN** the car's free space less its reserve fits only two of five waiting films
- **THEN** the sync queues those two and the others show Waiting for space

#### Scenario: Car fills up mid-file
- **WHEN** the car's disk fills while a video is arriving
- **THEN** that video and the rest of the queue stop, and Downloads says "Car box is full"

#### Scenario: Second sync
- **WHEN** a sync runs while videos from an earlier sync are still queued
- **THEN** those videos are not queued again

### Requirement: Resume a large file cut short
A large file (16 MB or more) whose upload was cut short (the car turned off, the Wi-Fi dropped, the
app left the foreground, or a tapped title took its place) SHALL go on from the bytes the car kept,
not from the start, when the car reports them and they belong to the same file. A file SHALL only
ever be sent whole or as such a remainder: never with a body that isn't the file.

#### Scenario: Car turned off mid-film
- **WHEN** 3 GB of a 5 GB film had arrived when the car turned off, and the phone syncs with it again
- **THEN** only the remaining 2 GB are sent

#### Scenario: Leftovers from an earlier version
- **WHEN** the app opens on screen with uploads queued by an earlier launch
- **THEN** they are dropped and queued afresh, resuming what the car kept

### Requirement: Play in the car before it has arrived
A title tapped Play on the car that isn't complete there SHALL be sent next whenever the app is
awake (in the foreground, or running the Sync to Car intent), ahead of every other title's files,
posters and subtitles included: the app SHALL stop the video being sent unless it is more than 80%
sent, send the wanted title, then queue the stopped one again.

#### Scenario: Tapped in the car while the phone is open
- **WHEN** the user taps Play on the car for a title not yet sent and the app is in the foreground
- **THEN** that title starts sending within a few seconds and the car plays it as it arrives

### Requirement: Say which titles can play while arriving
Each title SHALL tell the car whether it can play while arriving; only an MP4 or MOV whose index
(moov) comes after its media SHALL be marked as not.

#### Scenario: MP4 with its index at the end
- **WHEN** a downloaded original is an MP4 with moov after mdat
- **THEN** the catalog marks it not progressive and the car waits for the whole file

### Requirement: What was watched in the car reaches Jellyfin
Each sync SHALL first take the car's watch events, store them on the phone with the phone's own
time, acknowledge them to the car only once stored, and send them to Jellyfin as it does for
offline plays on the phone. The car's played flag SHALL be used as it is. The catalog sent
afterwards SHALL carry the merged positions.

#### Scenario: Episode finished in the car
- **WHEN** the user watches an episode to the end in the car and the phone next syncs
- **THEN** Jellyfin marks it played, Smart Downloads replaces it with the next episode on the phone, and that change reaches the car

#### Scenario: Server out of reach
- **WHEN** the phone syncs with the car while the server can't be reached
- **THEN** the events are kept on the phone and sent to Jellyfin later; the car's events are acknowledged

### Requirement: Remove from the car only what the phone removed
A title SHALL be removed from the car only when the phone removed its download: deleted by the
user, or taken away by Downloads for you or Smart Downloads. The phone SHALL remember each such
removal until the car has confirmed it. A title merely missing from the phone's list SHALL NOT be
removed. A title playing in the car SHALL be removed at a later sync. Removals SHALL happen before
new videos are queued.

#### Scenario: Episode deleted on the phone
- **WHEN** the user deletes a downloaded episode and the phone next syncs with the car
- **THEN** the car removes it

#### Scenario: Sign-out
- **WHEN** the user signs out (which deletes the phone's downloads) and later syncs with the car
- **THEN** nothing is removed from the car

### Requirement: Guards before changing the car
If the car was filled by a different server or user than the one signed in, a sync SHALL change
nothing in the car and the app SHALL offer Replace in the foreground. A sync that would remove
more than half of the car's videos SHALL ask the user in the foreground first.

#### Scenario: Different account
- **WHEN** the user signs in to another server and the phone finds the car
- **THEN** the car is left as it is and the app offers Replace, which empties the car and fills it from this account's downloads

#### Scenario: Large removal
- **WHEN** a sync would remove six of the car's ten videos
- **THEN** nothing is removed until the user confirms in the app

### Requirement: Syncs start on their own
A sync SHALL start when the app comes to the foreground, and while the app is open and the paired
car hasn't been found it SHALL look again every 20 s (the phone isn't told when the box joins its
hotspot). Syncing SHALL NOT affect playback on the phone. Local network access SHALL be asked for
in the foreground.

#### Scenario: Opening the app in the car
- **WHEN** the user opens the app with the box on the hotspot
- **THEN** a sync runs without any tap

### Requirement: Sync to Car from Shortcuts
A "Sync to Car" App Intent that runs without opening the app SHALL run the same sync for a
Shortcuts automation: it SHALL retry finding the box every 2 s for about 15 s, then end quietly if
there is none, and finish its own part within about 30 s, leaving videos to the background session.

#### Scenario: Car Bluetooth automation
- **WHEN** the user's Shortcuts automation runs "Wait 45 s → Sync to Car" after the car's Bluetooth connects and the box comes up within that time
- **THEN** the sync runs without the user opening the app, and the queued videos keep sending

#### Scenario: Box still booting
- **WHEN** the intent runs and no box answers for 15 s
- **THEN** it ends without a notification

### Requirement: Car states in Downloads
Once a box has been paired, the Downloads tab SHALL show for each title In car, Sending with its
progress, Waiting for car, Waiting for space, or Couldn't send with Try again, and the car's free
space; pairing, Replace and the removal confirmation SHALL be offered there. Before any box has
been paired, the Downloads tab SHALL look as it does today.

#### Scenario: No car
- **WHEN** a user without a car box opens Downloads
- **THEN** nothing about the car is shown

#### Scenario: Sending
- **WHEN** a film is being sent to the car
- **THEN** its row shows Sending with a percentage, and In car once the car has it
