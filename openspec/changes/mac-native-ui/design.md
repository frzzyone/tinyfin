# Design

## Decisions

- **AppKit controls in our own bar, not an `NSToolbar`.** A toolbar puts its items beside the window buttons, so the logo could not line up with the page. `NSSegmentedControl`, `NSPopUpButton` and `NSSearchField` are wrapped thinly; they follow the system's look on each macOS version. An `NSSegmentedControl` also reports a click on the tab already chosen, which leads back from a page; SwiftUI's picker doesn't.
- **The controls refuse first responder.** The page takes the arrows, Return and Space itself (`KeyMonitor`), and the system's ring once stuck on Home with keyboard navigation on.
- **Typed keys go straight to the search field** while it is being edited, so S and Space, which are menu shortcuts, never fire while typing.
- **The pages above a tab live in `BrowserModel.pages`.** Going back restores the outlined title. Only the page on top publishes its keyboard rows.
- **Links are `BrowserPage` values written as URLs** in an `AttributedString`, so the system wraps them, shows the hand and reads them out. Anything that isn't a page URL opens in the web browser.
- **A person only in episodes** (a guest star) has no film or series to show, so their page lists those episodes.
- **No Liquid Glass call for the quick look:** CI builds with Xcode 16, and the system material reads well over any artwork.
- **Discovery rows in a library** stay, but step aside once a filter or genre is picked, as they aren't filtered.

## Non-Goals

- The player window, sign-in pages, iPhone and Apple TV.
- A sidebar: it makes the app look like a file browser.
