## MODIFIED Requirements

### Requirement: Library list
The app SHALL show the video libraries (movies and TV shows) the signed-in user can access as tabs in a
bar that stays on every page, after a Home tab, in the order the server returns them. Libraries that don't
fit the window SHALL be under a More menu. Unsupported types (music, books, live TV) SHALL NOT be shown.
There SHALL be no sidebar. Choosing a tab, also the current one, SHALL leave any page opened above it.

#### Scenario: User with movie and TV libraries
- **WHEN** the user opens the app and has access to a Movies and a Shows library
- **THEN** the top bar shows Home, Movies and Shows, with Home selected

#### Scenario: Music library is hidden
- **WHEN** the user also has access to a Music library
- **THEN** no Music tab is shown

#### Scenario: Back to the library with its own tab
- **WHEN** the user opened a series from Shows and clicks Shows
- **THEN** the Shows library is showing again

### Requirement: Library contents
The app SHALL show a library's items as a grid of posters with titles that fills the window's width, with
the filters Unwatched, Recently Added, A–Z and Longest Unseen as one segmented control, a menu of the
library's genres, and a search that starts when the user types anywhere in the grid. Further items SHALL
load as the user scrolls.

#### Scenario: Open a movie library
- **WHEN** the user selects the Movies tab
- **THEN** the app shows movie posters with titles, Unwatched selected by default, with All Genres in the genre menu

#### Scenario: Type to filter
- **WHEN** the user types "he" with the grid showing
- **THEN** the grid narrows to titles matching "he" and shows the match count, without the user clicking a search field first

#### Scenario: Results stay while typing on
- **WHEN** results for "he" are showing and the user types another letter
- **THEN** they stay until the new results arrive, which start at the top of the page

#### Scenario: Large library
- **WHEN** a library contains more items than one page
- **THEN** additional items are loaded as the user scrolls near the end of the grid

#### Scenario: Item without artwork
- **WHEN** an item has no poster image on the server
- **THEN** the app shows a placeholder with the item's title instead of a broken image

### Requirement: Series navigation
The app SHALL show a TV series on one page: a header with its backdrop, title, facts, overview, links,
Resume or Play for the next-up episode (labelled with its season and episode) and Mark as Watched, then a
menu of its seasons, then the picked season's episodes in order. Specials SHALL come after the numbered
seasons, and a fully watched season SHALL be marked Watched in the menu. After playback or a change of
watched state, the page SHALL show the new progress and next-up episode.

#### Scenario: Browse to an episode
- **WHEN** the user opens a series and picks Season 2 in the season menu
- **THEN** Season 2's episodes replace Season 1's on the same page, in order, with their numbers, titles and watched marks

#### Scenario: Resume from the series
- **WHEN** the user stopped at 30 min into S2 E4 and opens the series
- **THEN** the header offers Resume S2 E4, and it resumes that episode where it stopped

#### Scenario: Back from an episode
- **WHEN** the user plays S2 E4 to the end from the series page and returns to it
- **THEN** E4 shows its watched mark and the header offers Play S2 E5

### Requirement: Item details
The app SHALL show a quick look panel for a playable item, opened by Space or a click, over a page that is
not dimmed: its poster (an episode's still), title, year or air date, runtime, format badges, overview,
links, progress and time left when partly watched, a close button, and Resume or Play, Start Over when
partly watched, and Mark as Watched or Unwatched. An episode SHALL also show the next one. ← and → SHALL
move to the neighbouring title; Esc, or a click outside, SHALL close it.

#### Scenario: Partly watched item
- **WHEN** the user opens the quick look of a movie they stopped at 42:10
- **THEN** it shows the time left and offers Resume and Start Over

#### Scenario: Unwatched item
- **WHEN** the user opens the quick look of a movie they have never played
- **THEN** it offers a single Play action and Mark as Watched

#### Scenario: Move along the row
- **WHEN** the quick look is open and the user presses →
- **THEN** the quick look shows the next title in the same row or grid without closing

#### Scenario: Double-click
- **WHEN** the user double-clicks a film
- **THEN** it plays, resuming where it stopped

#### Scenario: Next episode
- **WHEN** the user clicks the next episode in an episode's quick look
- **THEN** the panel shows that episode, and nothing starts playing

### Requirement: Episode rows
Each episode on the series page SHALL show its still (16:9) with a progress bar when partly watched, its
number and title, its runtime or the time left, the first two lines of its overview, and a watched mark.
Selecting an episode SHALL open its details; a play control on the still SHALL play it at once, resuming
where it stopped. On the Mac the episodes SHALL be a grid that fills the window's width.

#### Scenario: A partly watched episode
- **WHEN** the user stopped 28 min into a 48 min episode
- **THEN** its row shows a progress bar on the still and "20 min left"

#### Scenario: Play from the still
- **WHEN** the user activates the play control on that episode's still
- **THEN** it resumes at 28 min without opening its details

#### Scenario: Open an episode's details
- **WHEN** the user selects an episode elsewhere than the play control
- **THEN** its details open with Play, Mark as Watched and its full overview

## ADDED Requirements

### Requirement: Links between titles
On the Mac, the quick look and the series page SHALL link to the title's directors, cast, genres and
similar titles, each opening a page of the matching titles in the user's libraries, and from an episode to
its series and season. A trailer and the IMDb page SHALL open in the web browser. A link the server has
nothing for SHALL be left out.

#### Scenario: A director's other films
- **WHEN** the user clicks the director in a film's quick look
- **THEN** a page with that name lists every film and series of theirs in the libraries

#### Scenario: Back
- **WHEN** the user presses Esc or Back on that page
- **THEN** the page they came from returns with the same title outlined

#### Scenario: No trailer
- **WHEN** the server has no trailer for the title
- **THEN** no Trailer link is shown

### Requirement: Mac menus
Right-clicking a title SHALL offer what its quick look does, without opening it. The menu bar SHALL list
Home, the libraries, Back, Find, Quick Look and Surprise Me with their keys, and Mark as Watched and Go to
Series for the title outlined or in the quick look. Typing in the search field
SHALL NOT trigger any of them.

#### Scenario: Mark from the grid
- **WHEN** the user right-clicks a film and chooses Mark as Watched
- **THEN** its poster shows the watched mark without the grid moving

#### Scenario: Typing an s
- **WHEN** the search field holds "clas" and the user types "s"
- **THEN** the field holds "class" and Surprise Me doesn't run
