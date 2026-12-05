# Design

## Context

Each device shows a series differently today:

- **Mac:** `BrowserView` pushes `SeriesView` (season names) and then `SeasonView` (episode titles), both in `App/Shared/Views/LibraryViews.swift`. An episode opens the quick look.
- **iPhone:** the detail sheet of a series shows **Open series**, which pushes the same two views inside the sheet. An episode calls `browser.openQuickLook`, which swaps the sheet over to the episode, so there is no way back to the series.
- **Apple TV:** `TVDetailView` is the closest to the target. It has the header, `SeriesModel`, `TVPill` season pills and a `TVShelf` of `.still` `ItemCard`s. `ItemCard(inSeries:)` already shows "4 · Title" and the time left.

`SeriesModel` already does most of the work: it opens on the next-up episode's season, guards against a slow answer for a season picked earlier, and has `refresh()`. Only the TV uses it.

Episodes come from `/Shows/{id}/Episodes` with `cardFields`, which include `Overview`. The still is the episode's Primary image. The API needs no change.

## Goals / Non-Goals

**Goals:**
- One model, `SeriesModel`, behind all three devices.
- One set of episode-row and season-pill views shared by the Mac and iPhone.
- The TV reuses its own shelf and card.

**Non-Goals:**
- Marking a whole season watched.
- Sorting or filtering episodes.
- Showing missing or unaired episodes. The server's default leaves them out.
- A grid of season posters.
- Changing the Downloads tab's own series view (`PhoneDownloadedSeriesView`).

## Decisions

### `SeriesModel` grows three small things

Only the series pages ever show a season item (search asks for movies, series and episodes), so no entry point opens a season on its own and the page needs no "start on this season".


1. **Specials last:** seasons with `indexNumber == 0` move after the numbered ones. Jellyfin lists them first, and nobody starts a show with its specials.
2. **A next-up failure is not a page failure:** `load()` asks for next-up with `try?`. Today one `try` fails the whole page. Offline on the iPhone, `CachedLibrary` throws `notSaved` for a next-up never fetched, which would hide seasons that are saved. Without a next-up, Resume points at the opening season's first unplayed episode, else its first episode. That fallback is fixed at load: picking another season doesn't change what Resume plays (`testWithoutNextUpPlaysTheFirstEpisode`).
3. **`scrollTarget`:** the id of the next-up episode when it is in the season shown and isn't its first episode (a show not started opens at the top, with the header in view), else nil. Views scroll to it once, on first load, and not after the user picks another season.

Alternative considered: a new model just for the Mac and iPhone. Rejected, because the TV already proves `SeriesModel`'s shape.

### Shared views in a new `App/Shared/Views/SeriesViews.swift`

- **`SeasonPills(model:)`:**
  - a sideways `ScrollView` of capsule buttons, with a watched check on fully played seasons;
  - styled like the browser's filter pills;
  - the TV keeps `TVPill`, because focus styling differs.
- **`EpisodeRow(episode:onOpen:onPlay:)`:**
  - **Still:** 16:9 `Artwork`, 160 pt wide on iPhone and 240 pt on Mac, with `ProgressLine` along its bottom and a play glyph button over it.
  - **Text:** "4 · Title", then the runtime or `ItemLabels.timeLeft`, then the overview limited to 2 lines. The watched check sits on the still's corner, as on posters: beside the title it looked like the download control's Downloaded check.
  - **iPhone only:** the `DownloadControl` icon beside the row (a button inside a button takes no taps, as today), and the offline dimming overlay from `ItemCard`.
- **`EpisodeList(model:onOpen:onPlay:)`:**
  - a `LazyVStack` of rows inside the page's `ScrollView`;
  - `ScrollViewReader.scrollTo(model.scrollTarget)` once loading has finished, with the episode a quarter of the way down so the one before it and the title bar stay clear.

Alternative considered: making `ItemCard` grow a row layout. Rejected, because the card is shaped around a poster and is already busy. A separate row is simpler.

### Per device

- **Mac:**
  - A new `SeriesPage(series:)` view: a header with the backdrop, title, `ItemLabels.facts`, Resume/Play SxEy, Mark watched and the overview, then the pills, then `EpisodeList`.
  - `BrowserView.destination` routes `.series` to it; the `.season` case goes.
  - Opening an episode calls `browser.openQuickLook(episode, in: model.episodes)`, so ← and → step through the season.
  - Play goes through `BrowserView.play`, which the page receives as a closure like `HomeView`'s `onPlay`.
- **iPhone:**
  - `PhoneDetailSheet` keeps its header. For a series:
    - the actions become Resume/Play SxEy and Mark watched;
    - the pills and `EpisodeList` follow the overview;
    - the **Open series** link and the series and season destinations go away.
  - An episode is pushed onto the sheet's `NavigationStack` as `PhoneDetailContent(item:)`. That is the sheet's current scroll content pulled out into its own view, so the episode's details look the same as anywhere else and Back returns to the series.
  - The sideways swipe that steps titles stays on the sheet's root only, so it doesn't fight Back.
  - The `TJ_PHONE_OPEN=series` hook now means "open the first episode of the series sheet", which still exercises the push.
- **Apple TV:**
  - `TVDetailView` keeps its layout.
  - `TVShelf` and `ItemCard` get `overviewLines`. The series shelf passes 2, and the card shows that many lines of overview under its two text lines.
  - The card wraps its `NavigationLink` in `.onPlayPauseCommand { play(item, resume: item.resumePositionSeconds != nil) }`.
  - The shelf brings the next-up card into view once with `.scrollPosition(id:)` (tvOS 17), and uses `.contentMargins` instead of padding so the card lines up with the side margin. Focus moving down from the pills lands on the nearest card, which is that one.
- **Keeping the page current (Mac and iPhone):**
  - The page calls `SeriesModel.refresh()` when the player stops (`model.player.status` back to idle or ended, as `BrowserView` and `PhoneTabsView` already watch for Home), when the Mac's quick look closes, and when the iPhone's pushed episode is popped.
  - Marking an episode in its details is covered by the last two. The TV already refreshes through `task(id: playbackEnded)`.
- **Offline on the iPhone:**
  - The sheet builds `SeriesModel` on `model.library` (the cached service), never on `model.client`.
  - While offline, Resume SxEy shows only when that episode has a done download record, the still's play button only on downloaded episodes, and Mark watched not at all (the same `canPlay`/`onPhone` rules the sheet uses for a single title).
- **Mark watched on the series:**
  - `markPlayed(series.id)` exists on the server and is already used by the TV.
  - Afterwards `SeriesModel.refresh()` reloads the season and next-up.
  - On the Mac it is new. On the iPhone it replaces the sheet's per-title mark, which marks the series item.

## Risks / Trade-offs

- **[A season of 60+ episodes renders many rows.]** Mitigation: `LazyVStack`, and stills at `maxWidth` 480 px, not the backdrop size.
- **[`scrollTo` before the lazy rows exist does nothing.]** Mitigation: scroll after `episodes` is set, inside a `task(id: scrollTarget)`, and test it in the simulator on a long season (the Docker server's fixtures can be given 20 episodes).
- **[Swiping between titles on the iPhone versus Back.]** Mitigation: the swipe gesture sits on the root content only.
- **[The TV's `.onPlayPauseCommand` on a focused `NavigationLink`.]** Mitigation: verify in the simulator, whose remote has Play/Pause. If focus eats it, attach it to the shelf and read the focused id with `@FocusState`.

## Migration Plan

UI only. `SeriesView` and `SeasonView` are deleted in the same change. The offline cache keys (`seasons|`, `episodes|`, `item|`, `nextUp|`) stay as they are, so pages saved for offline use still serve.
