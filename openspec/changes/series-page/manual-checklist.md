# Manual checklist

Checked on 2026-12-05 against Jellyfin 12.4 in Docker, with a made-up series: Specials plus a
3-episode Season 1 and a 20-episode Season 2, with NFO overviews, 6 s fixture videos, and next up
S2 E14 two-thirds watched.

- **Mac:**
  - The page opened on Season 2, scrolled so E14 was in view with E13 above it, with time left and
    a progress bar on E14.
  - For a user who had watched nothing, it opened at the top with Play S1 E1 and pills reading
    Season 1, Season 2, Specials.
  - The quick look opened over the page.
  - After E14 was played to its end, the row showed its watched check without a reload.

- **iPhone 17 simulator:**
  - The sheet opened on Season 2 with the next episode in view.
  - The unwatched user saw Play S1 E1, Mark watched and the pills at the top.
  - An episode opened inside the sheet with a Back button.
  - With the server stopped, the episodes Downloads for you had fetched were bright with play
    buttons, the rest were dimmed as Not downloaded with none, the header offered Play S2 E15 and
    no Mark watched, and the finished Season 1 pill carried its check.
- **Apple TV 4K simulator:** the page opened on Season 2 with the S2 E15 card at the side margin,
  two lines of overview under each card, and Play S2 E15.

What still needs a person and real devices:

- [ ] A long-running show (several seasons, real artwork) on the Mac, iPhone and Apple TV:
      - opens on the season you're up to, with the next episode in view;
      - Specials come last;
      - stills and overviews read well.
- [ ] The play button on a still starts that episode, resuming where you stopped, on the Mac and
      iPhone.
- [ ] Choosing an episode opens its details (the quick look on the Mac, inside the sheet on the
      iPhone, where Back returns to the series), and marking it watched there shows on the row
      afterwards.
- [ ] iPhone: play an episode from the series sheet to its end (or mark one watched in its pushed
      details and go Back); the row and Resume update without closing the sheet. (Checked on the
      Mac only; the iPhone uses the same refresh.)
- [ ] iPhone: dragging the season pills sideways scrolls them, and doesn't step the sheet to the
      neighbouring title.
- [ ] Apple TV, with the real remote:
      - moving down from the pills lands on the next-up episode;
      - Play/Pause on a focused episode plays it without opening its page.
- [ ] iPhone in flight mode, for a series browsed before:
      - the page shows;
      - downloaded episodes are bright with a play button;
      - the others are dimmed with none;
      - there's no Mark watched.
