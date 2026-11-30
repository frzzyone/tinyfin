# Manual checklist

Verified on 2026-11-30 against Jellyfin 12.4.0 in Docker, with the Mac debug build and the iPhone
18 Pro Max simulator: the Mac queued a film, the phone took it on its next launch as a user
download, the queue emptied, and the Mac offered Download to iPhone again. On 2026-11-30 the user checked the first two
items below with 1.4.0 (25) on their own server, iPhone (TestFlight) and Mac. What still needs a
person and real devices:

- [x] On the user's own server: queue a film on the Mac in the evening, open Tinyfin on the iPhone on
      Wi-Fi, and the film is in Downloads.
- [ ] Leave the iPhone closed overnight with a film queued: whether a background refresh took it by
      morning (iOS decides; at most every 6 hours).
- [x] After the phone has synced, a film it holds shows On iPhone (disabled) in the Mac's quick look,
      and a newly downloaded film's poster appears in Downloads while it is still downloading.
- [ ] A Mac signed in to a user with no iPhone: no Download to iPhone in any quick look.
