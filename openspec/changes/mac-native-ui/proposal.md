# Proposal

## Why

Users say the Mac app is "not native enough". The controls are drawn by hand (underlined text tabs, pills, a search capsule), nothing answers a right-click, the menu bar lists almost none of what the app can do, the quick look dims the page like a website, and nothing in it can be clicked. The logo also doesn't line up with the page.

## What Changes

- The top bar stays on every page. The logo lines up with the page's left edge; the tabs, search field and account button are the Mac's own controls. Libraries that don't fit go under **More**.
- Right-clicking a title gives Play or Resume, Quick Look, Mark as Watched, Download to Phone, and Go to Series for an episode.
- The View menu lists Back, Home and the libraries, Quick Look and Surprise Me; the Edit menu lists Find.
- The quick look is a translucent panel with a close button, over a page that isn't dimmed. Director, cast, genres, More Like This, the series and the season are links inside the app; Trailer and IMDb open in the web browser. An episode shows its still and the next episode.
- New pages for a person, a genre and similar titles.
- The series page gets the same top picture as Home, the same links, a season menu in place of the pills, and episodes in a grid.
- A library's genre pills become one menu.
- The key hints on the page go away; the menus show the keys.

## Capabilities

### Modified Capabilities

- `library-browsing`: tabs, library contents, item details, series navigation, episode rows, keyboard browsing; new requirements for links and for menus.

## Impact

- Mac only, except that `BaseItem` decodes people, trailers and web links.
- The iPhone and Apple TV keep their own look.
