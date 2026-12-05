# Proposal

## Why

A series is the slowest thing to browse in Tinyfin. On the Mac and iPhone it is a plain list of season names, then a plain list of episode titles, so it takes two pages to reach an episode. The episodes show no picture, no overview and no time left, and nothing points at the episode the user is up to. The Apple TV has season pills, but its episode cards show only a still and a title. Series are most of what people watch, so this page should be as good as Home.

## What Changes

- One series page replaces the season list and the episode list. It has:
  - a header with the backdrop, title and facts, **Resume S2 E4** (or **Play S1 E1**) for the next-up episode, **Mark watched**, and the overview;
  - a row of season pills, with Specials last and a check on seasons that are fully watched;
  - the chosen season's episodes.
- Each episode row on the Mac and iPhone shows:
  - a 16:9 still with a progress bar and a play button;
  - "4 · Title" and its runtime, or the time left when partly watched;
  - a two-line overview and a watched check;
  - on the iPhone, the download control and the offline dimming.
- The Apple TV keeps its horizontal row of episode cards under the pills (same size); the cards add two lines of overview, and the row opens focused on the next-up episode. Play/Pause on the remote plays the focused episode.
- The page opens on the season of the next-up episode, scrolled to it, and follows playback and Mark watched (new progress, next Resume).
- Offline on the iPhone, only downloaded episodes offer Resume or the still's play button, and Mark watched is hidden.
- Selecting an episode opens its details as it does today:
  - on the Mac, the quick look;
  - on the iPhone, its details inside the same sheet, where Back returns to the series;
  - on the Apple TV, its page.
- On the iPhone, a series' sheet is the series page itself, so the extra **Open series** step goes away.
- **BREAKING (UI only):** `SeriesView` and `SeasonView` are removed. There is no separate season page any more.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `library-browsing`: the **Series navigation** requirement becomes the series page: header, season pills, rich episode rows, and opening on the next-up episode.
- `iphone-app`: in **Browsing on iPhone**, a series' sheet shows the series page, and an episode's details open inside the sheet.
- `apple-tv-app`: a new **Series page on the TV** requirement: episode cards with overview, opening on the next-up episode, Play/Pause plays the focused one. **Browsing with the remote** is unchanged.

## Impact

- **`App/Shared/Library/SeriesModel.swift`:**
  - puts Specials last;
  - treats a failed next-up as "no next-up" instead of an error, which also covers offline on the iPhone;
  - names the episode to scroll to.
- **New `App/Shared/Views/SeriesViews.swift`:** the season pills and the episode rows, shared by the Mac and iPhone. This replaces `SeriesView` and `SeasonView` in `LibraryViews.swift`.
- **Mac:** `App/macOS/Views/BrowserView.swift` routes a series to the new page, and the new page has its own header.
- **iPhone:**
  - `App/iOS/PhoneDetailSheet.swift` shows the series page for a series, and pushes an episode's details inside the sheet;
  - the `TJ_PHONE_OPEN=series` debug hook changes with it.
- **Apple TV:** `App/tvOS/TVDetailView.swift` and its episode card get the overview, time left, focus on the next-up episode, and Play/Pause.
- **Tests:** `App/Tests/SeriesModelTests.swift`.
- **Server and dependencies:** no change. The episodes call already asks for `Overview`, and episode stills are their Primary images.
