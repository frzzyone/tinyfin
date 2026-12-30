# Design

## Decisions

- **Each tab has its own navigation path of `BrowserPage`s**, the type the Mac uses. A link in a sheet closes the sheet and pushes the page on the tab behind it, so Back is always the system's.
- **Sheets are for what plays, pages for what is browsed.** A series was a sheet with a stack inside, which gave an episode an empty bar and two ways back. Swiping a sheet sideways therefore skips the series in a mixed row.
- **The search tab uses the tab role of iOS 18**, and iOS 26 is asked to open its field at once, which also draws it apart from the other tabs. iOS 17 keeps an ordinary tab.
- **Home and the series page keep their own headers** (the logo; the picture under the status bar). The other pages use the system's large title.
- **A link to the series page under the sheet** only closes the sheet and picks the season; the page isn't built again.
- **A series page opens at its top** when the next episode is among the season's first three; further on it scrolls to it, as before.
- **Offline there are no links**: the pages they lead to need the server.

## Non-Goals

- The player, sign-in, the car section and the Apple TV app.
