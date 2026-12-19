# Proposal

## Why

On the Mac, Download to phone is offered for films and episodes but not for a series, so getting
the next few episodes of a show onto the phone (and from there into the car) means opening each
episode. The user wants the series' quick look to queue them in one press.

## What Changes

- A series on the Mac, on its page and in its quick look, offers **Download to phone** (once an iPhone of the same
  user has synced). Pressing it queues the series' next three episodes not yet watched, not on the
  iPhone and not already queued: an episode in progress first, then the unwatched ones after the
  last watched episode, in order (specials left out). Once the phone has them, it queues the three after those.
- It then reads Queued for phone, like a film; pressing that takes them off the queue. When every
  episode is watched it queues the first ones again, to rewatch.
- The iPhone takes them as it takes any title the Mac queued; nothing changes on the phone.
- **BREAKING (behaviour):** the requirement that a series' quick look has no Download to phone is
  replaced.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `iphone-downloads`: "Download to iPhone from the Mac" covers a series too (its next three
  unwatched episodes), and the Mac's labels say "phone". "The iPhone takes what the Mac sent" is
  corrected: after the phone takes a title the Mac shows On phone.

## Impact

- JellyfinKit: a call for all of a series' episodes in order with the user's watched state.
- App/Shared/Downloads/SendToPhone.swift: the pure choice of a series' next three, and queueing
  several titles in one write; tested.
- App/macOS/Views/SendSeriesButton.swift: the series button (Download to phone, Queued for phone, On phone), used by
  QuickLookView.swift and SeriesPage.swift.
