# Tasks

## 1. Model

- [x] 1.1 `SeriesModel`: Specials (`indexNumber == 0`) after numbered seasons, next-up fetched with `try?` (fallback, fixed at load: the opening season's first unplayed episode, else its first), and `scrollTarget` (the next-up id when it is in the shown season); verify with `SeriesModelTests`: Specials last, a failing next-up still shows seasons and episodes with Resume on the first unplayed one, `scrollTarget` set on load and nil after picking another season; the existing three tests still pass

## 2. Shared views (Mac and iPhone)

- [x] 2.1 `App/Shared/Views/SeriesViews.swift`: `SeasonPills`, `EpisodeRow` (still with progress bar and play button, "4 · Title", runtime or time left, 2-line overview, watched check; iPhone: `DownloadControl` beside it and the offline dimming), `EpisodeList` scrolling to `scrollTarget` once; delete `SeriesView`/`SeasonView` from `LibraryViews.swift`; verify the macOS, iOS and tvOS targets build

## 3. Mac

- [x] 3.1 `SeriesPage(series:)` with header (backdrop, title, facts, Resume/Play SxEy, Mark watched, overview), pills and `EpisodeList`; `BrowserView` routes `.series` to it (the `.season` case goes); refresh when the player stops and when the quick look closes; an episode opens the quick look over the season (← → step through it), the still's button plays; verify with a debug build against the Docker server: a screenshot of the page opened on the next-up season, the quick look opened from a row, and after playing an episode to its end the row shows watched and Resume moves on

## 4. iPhone

- [x] 4.1 `PhoneDetailSheet`: pull the scroll content into `PhoneDetailContent(item:)`; for a series show Resume/Play SxEy, Mark watched, pills and `EpisodeList` after the overview, with no Open series; an episode pushes `PhoneDetailContent` in the sheet's stack (Back returns, the title swipe only on the root); refresh when the player stops and when the episode is popped; built on `model.library`; offline, Resume and the still's play button only for downloaded episodes and no Mark watched; `TJ_PHONE_OPEN=series` opens the first episode; verify in the iPhone simulator against the Docker server: screenshots of the series sheet scrolled to next up, an episode pushed, and offline (server stopped) with a downloaded episode bright with its play button and the rest dimmed with none, and no Mark watched

## 5. Apple TV

- [x] 5.1 `TVShelf`/`ItemCard`: 2 lines of overview on series episode cards; focus and scroll on the next-up card; Play/Pause on a focused card plays it (resuming); verify in the Apple TV simulator: a screenshot of a series opened on its next-up episode, and Play/Pause starting the focused episode (`TJ_AUTOSTOP=10`) (the simulator's remote buttons can't be pressed from a script: Play/Pause is on the manual checklist)

## 6. Specs and docs

- [x] 6.1 Run all macOS app tests (`xcodebuild test … -scheme TinyJellyfin`); README's browsing paragraph describes the series page; `openspec validate series-page --strict`; a `manual-checklist.md` (a long-running show on a real device: opens on next up, pills with Specials last, play from the still, TV Play/Pause on the real remote); commit and push both branches; remove the Docker server and simulator installs afterwards

## Workflow follow-up

- Archive with `/opsx:archive series-page` after the manual checklist is run.
- Release notes (Mac 1.5.0 on GitHub, TestFlight 27): also list the fix from 3845a24, Home rows show each title once. Mac 1.4.0 drew a blank card in Recently added when Jellyfin's Latest listed a series twice, and the iPhone 1.4.0 and Apple TV 1.3.0 builds have the same bug.
