# iphone-offline-browsing Specification

## Purpose
Browsing the library on the iPhone while the server is out of reach: what the phone last loaded
stays browsable, downloaded titles play, and the app moves in and out of this state by itself.

## Requirements

### Requirement: Offline when the server can't be reached
The iPhone app SHALL browse offline whenever the user's server cannot be reached, whether there is
no network or the network is up and the server does not answer, and SHALL return to normal
browsing by itself once the server answers again (on regaining a network, on coming back to the
app, or on Try again). There SHALL be no setting or switch for it. While offline, the app SHALL
NOT wait on the server before showing a page.

#### Scenario: Flight mode
- **WHEN** the user turns on flight mode and opens Home
- **THEN** Home shows what the phone last loaded at once, with the offline note

#### Scenario: Home-only server on cellular
- **WHEN** the phone is on cellular and the server is only reachable at home
- **THEN** within a few seconds the app browses offline, and pages after that open without waiting

#### Scenario: Back home
- **WHEN** the phone joins the home Wi-Fi while offline
- **THEN** the offline note goes away and Home reloads from the server without the user doing anything

### Requirement: Browse what the phone last loaded
Offline, Home, the library tabs (their rows, filters, genres and grid pages), series and seasons
SHALL show what the phone last loaded from the server for that page, with the artwork it already
has. A page the phone never loaded SHALL say it isn't available offline. The saved pages SHALL be
kept only on the phone, for the signed-in user, and SHALL be deleted on sign-out.

#### Scenario: A library tab offline
- **WHEN** the user opened the Films tab yesterday and opens it again in flight mode
- **THEN** its rows and grid show the same films with their posters

#### Scenario: A series never opened
- **WHEN** the user opens a series offline whose page the phone never loaded
- **THEN** the page says it isn't available offline, instead of an error

#### Scenario: Signed out
- **WHEN** the user signs out
- **THEN** the saved pages are deleted with the downloads

### Requirement: What plays offline
Offline, a downloaded title SHALL play as it does online. Every other film or episode SHALL be
dimmed and marked Not downloaded wherever it is shown, and its detail sheet SHALL open without Play,
Mark watched or Download. A series SHALL be dimmed when none of its episodes is downloaded.

#### Scenario: A row offline
- **WHEN** the user scrolls Recently added offline with one of its films downloaded
- **THEN** that film looks as usual and the others are dimmed with Not downloaded

#### Scenario: Tapping a title that isn't on the phone
- **WHEN** the user taps a dimmed film offline
- **THEN** its detail sheet opens with its facts and overview and no Play

### Requirement: Downloads first on Home
Offline, Home SHALL lead with what can play: Continue watching from the downloads the user has
started (with the positions the phone keeps), and Next up with the next downloaded episode of each
series, each row shown only when it has something. The hero SHALL be the first of those, and the
rows the phone last loaded SHALL follow. A note at the top SHALL say the app is offline and showing
what it last loaded, with Try again.

#### Scenario: Halfway through a downloaded film
- **WHEN** the user stopped a downloaded film at 40 minutes on the plane and opens Home
- **THEN** the hero is that film with Resume from 40 minutes

#### Scenario: Next episode downloaded
- **WHEN** the user watched episode 3 of a series offline and episode 4 is downloaded
- **THEN** Next up on Home shows episode 4

### Requirement: Search offline
Offline, Search SHALL find titles by name among those the phone last loaded and the downloads,
without the server, ignoring case and accents.

#### Scenario: Search on the plane
- **WHEN** the user types "amelie" offline and the phone loaded "Amélie" in a library tab earlier
- **THEN** Amélie is in the results, dimmed unless it is downloaded
