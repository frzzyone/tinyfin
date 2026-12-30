## MODIFIED Requirements

### Requirement: Browsing on iPhone
The app SHALL offer Home, one tab per video library (named after it), Downloads and Search, with Home
showing the resume hero and the same rows as the Mac app, each row scrolling sideways. A library and the
search results SHALL offer the filters and the genres as menus. Tapping a film or an episode SHALL open a
detail sheet; tapping a series SHALL open its page, with Back.

#### Scenario: Resume from Home
- **WHEN** the user opens the app with a film half watched
- **THEN** the hero shows that film with its time left, and tapping Resume starts it where it stopped

#### Scenario: Detail sheet
- **WHEN** the user taps a film's poster in a row
- **THEN** a sheet rises with the title's details and actions, and swiping it down or its close button returns to the row

#### Scenario: Series sheet
- **WHEN** the user taps a series' poster, then an episode in its list
- **THEN** the page shows the series' seasons and episodes, then that episode's sheet, and closing it returns to the page where it was

#### Scenario: Filter by genre
- **WHEN** the user picks Comedy in a library's genre menu
- **THEN** the grid shows that library's comedies, and the menu reads Comedy

## ADDED Requirements

### Requirement: Details on iPhone
The detail sheet SHALL show the title's picture (an episode's still), facts, overview, progress, Resume or
Play, Start Over when partly watched, Mark as Watched or Unwatched, and Download. An episode SHALL also link
to its series and season and show the next episode. A sideways swipe SHALL move to the neighbouring title.

#### Scenario: Next episode
- **WHEN** the user taps the next episode in an episode's sheet
- **THEN** the sheet shows that episode, and nothing starts playing

#### Scenario: From an episode to its season
- **WHEN** the user taps Season 2 in an episode's sheet
- **THEN** the sheet closes and the series' page shows Season 2

### Requirement: Series page on iPhone
A series' page SHALL show its picture, facts, links, overview, Resume or Play for the next episode, Mark as
Watched, a menu of its seasons (when more than one) with the watched ones marked, and the picked season's episodes. Tapping an
episode SHALL open its sheet over the page; tapping its still SHALL play it.

#### Scenario: Another season
- **WHEN** the user picks Season 2 in the season menu
- **THEN** Season 2's episodes replace Season 1's on the same page

### Requirement: Links on iPhone
The sheet and the series page SHALL link to the title's genres, directors, cast and similar titles, each
opening a page of the matching titles in the user's libraries; a trailer and the IMDb page SHALL open in the
web browser. Links the server has nothing for SHALL be left out. Offline there SHALL be none.

#### Scenario: A director's other films
- **WHEN** the user taps the director in a film's sheet
- **THEN** the sheet closes and a page with that name lists their films and series in the libraries

### Requirement: Touch and hold
Touching and holding a title SHALL offer Play or Resume, Start Over when partly watched, Mark as Watched or
Unwatched, and Download or what can be done with its download; for a series Open and Mark as Watched; for an
episode also Go to Series. Offline it SHALL offer only what works without the server.

#### Scenario: Mark from a row
- **WHEN** the user holds a film's poster and chooses Mark as Watched
- **THEN** its poster shows the watched mark

#### Scenario: Offline
- **WHEN** the user holds a downloaded film with no connection
- **THEN** the menu offers Play and Delete Download, and no Mark as Watched
