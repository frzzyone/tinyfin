# Tasks

## 1. Saved answers

- [x] 1.1 `CachedLibrary` (App/Shared/Library): a `LibraryService` around another one that saves each answer as JSON under a key per call and arguments, in a folder per server and user, and serves it when the call fails with a network error or while offline (`OfflineError.notSaved` when there is none); `markPlayed` never served; verify with AppLogicTests against a fake service: online forwards and saves, a network failure returns the saved answer, a missing key throws notSaved, two `ItemQuery`s that differ only in page or filter keep separate answers, a server error (500) is not hidden by the cache
- [x] 1.2 Offline search in `CachedLibrary.items(_:)`: with a search term while offline, the saved items plus the download records' items, de-duplicated, matched by name ignoring case and accents, sorted by name; verify with a test ("amelie" finds "Amélie" from a saved grid page and a downloaded episode by its name)
- [x] 1.3 Sign-out deletes the folder; verify with a test, and that `Downloads.signOut` and the cache's clear both run from `AppModel.signOut`

## 2. Reachability

- [x] 2.1 `ServerReachability`: offline on a network failure from `CachedLibrary` or no network from the path monitor; online only after `GET /System/Info/Public` answers within 4 s, probed at launch before Home loads, on a path change, on return to the foreground, on Try again and pull-to-refresh, and every 60 s while offline in the foreground; verify with tests using a stub probe (a failure flips offline and later calls skip the service; a successful probe flips back; no probe loop while online)
- [x] 2.2 Wire it into the iPhone app: `AppModel.library` (the client itself on the Mac and Apple TV), `PhoneTabsView`, `PhoneLibraryView`, `PhoneSearchView`, `SeriesView`/`SeasonView` and the detail sheet load through it; going online reloads Home and the library list and runs the downloads sync; build the Mac and Apple TV targets to confirm they are unchanged, and run the macOS app tests

## 3. Offline Home and cards

- [x] 3.1 `OfflineHome`: Continue watching and Next up from done download records (rules in design.md), and saved items shown with a download's own `userData`; `HomeModel` leads with them and picks the hero from them when offline; verify with HomeModel tests (a film stopped at 40 min is the hero with Resume; episode 4 after a played episode 3 is Next up; an unstarted series isn't; rows with nothing are hidden)
- [x] 3.2 Home's offline note (offline, showing what was last loaded, Try again) replaces `PhoneOfflineNote`'s dead end; opening with no connection stays on Home instead of switching to Downloads (`PhoneTabsView`); "Not available offline" for a page never loaded; verify with a test of the tab choice and a screenshot of Home offline in the simulator (the jump to Downloads was removed outright, so no tab choice is left to test; the screenshots show Home offline)
- [x] 3.3 `ItemCard` dims a film or episode that isn't downloaded, and a series with no downloaded episode, with a Not downloaded line, offline only; the detail sheet hides Play, Mark watched and Download offline for those; verify with a screenshot of a row offline with one downloaded film

## 4. End to end

- [x] 4.1 On the iPhone simulator against the local Jellyfin in Docker (`TJ_SERVER`/`TJ_USER`, one film downloaded with `TJ_DOWNLOAD`): browse Home, a library tab and a series, then stop the container: within a few seconds Home shows the offline note, the downloaded rows first and the saved rows dimmed; the tab, the series and Search ("amelie"-style accent test with a fixture title) work; the downloaded film plays; start the container again and Home reloads by itself within a minute; screenshots of each; then uninstall and remove the container
- [x] 4.2 Specs and docs: README's Downloads paragraph says offline browsing shows the last-loaded library with downloads first; `openspec validate offline-browsing --strict`; a `manual-checklist.md` for the user's devices (flight mode on a real flight or flight mode, a home-only server on cellular, the return home)
