# Tasks

## 1. JellyfinKit

- [x] 1.1 `TrickplayInfo` and `BaseItem.trickplay`, the choice of entry for a media source, and `tile(at:)`, with tests (decoding the demo's JSON shape, tile positions, clamping)
- [x] 1.2 The request for one sheet (path, media source, Authorization header), with an endpoint test

## 2. Shared player

- [x] 2.1 `TrickplayPreviews`: loads sheets one at a time with the newest request winning, keeps at most two decoded, never retries a failed sheet; tests for the order of loads and the crop
- [x] 2.2 `PlaybackService.trickplaySheet` (server: the request; downloads: none) and the controller builds the previews for the playing source, cleared on stop

## 3. Players

- [x] 3.1 Mac: the still above the seek bar's knob while dragging or swiping on the trackpad
- [x] 3.2 iPhone: above the slider while dragging, and in the swipe's time indicator
- [x] 3.3 Apple TV: above the scrub marker while swiping
- [x] 3.4 Check on the demo server on the Mac, the iPhone simulator and the Apple TV simulator (screenshots); README and BACKLOG updated
