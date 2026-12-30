# iPhone: native controls and links, like the Mac

## Why

The iPhone app draws its own titles, search field, filter pills and outlined buttons, and nothing in a title's details leads anywhere. The Mac app was redesigned with native controls and links; the iPhone follows.

## What Changes

- Library, Search and Downloads titles, the search field, filter and genre menus and buttons are the system's. Search is the system's search tab where iOS has one.
- A film's or an episode's sheet gains links (genres, director, cast, More Like This, trailer, IMDb), a close button and, for an episode, its own picture, its series and season, and the next episode.
- A series opens as a page with Back instead of a sheet, with a menu for its seasons.
- Touching and holding a title offers Play, Mark as Watched and Download.
- Download says only "Download"; its expected size is no longer on the button.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `iphone-app`: browsing, details, series page, links and touch-and-hold menus.
- `iphone-downloads`: the Download button's label.

## Impact

`App/iOS`, and pieces shared with the Mac (`LinkLine`, `CreditLines`, `BrowserPage`). The player, offline browsing and the Apple TV app are unchanged.
