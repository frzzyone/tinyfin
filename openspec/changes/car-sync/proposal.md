# Proposal

## Why

The user watches in the car on an Android box (a CarLinkit Tbox running Tinyfin Car, built in the
separate tinybox project) that joins the iPhone's Personal Hotspot. Today nothing gets the phone's
downloads onto it. The phone already holds films and episodes the user is about to watch, so it
should keep the car stocked by itself, carry back what was watched there, and let the car play a
title that hasn't arrived yet.

## What Changes

- The iPhone app finds the car box (by Bonjour, then on its Personal Hotspot at 172.20.10.2–14:8765,
  then on the Wi-Fi network it's on) and pairs with it once, with a 6-digit code shown on the car
  screen. The token lives in the Keychain. No settings screen.
- Every sync makes the car hold what the phone's Downloads hold:
  - it sends each download as it is (no car copies in v1), with its subtitles and poster first;
  - it takes back what was watched in the car and passes it to Jellyfin like an offline phone play;
  - it removes a title from the car only when the phone removed it (deleted by the user, or
    rotated out by Downloads for you / Smart Downloads), never because a list came back empty.
    Signing out or switching server never touches the car.
- A title tapped Play on the car that isn't there yet jumps the queue while the phone is awake, and
  the car plays it while it arrives.
- Syncs start when the app comes to the foreground (and every 20 s while it's open and the car
  hasn't been found),
  and from a "Sync to Car" App Intent the user wires to a Shortcuts automation (car Bluetooth
  connects → Wait 45 s → Sync to Car). Videos then carry on in a background upload session.
- The Downloads tab shows, per title, In car / Sending n% / Waiting for car, plus pairing and the
  guard prompts (another account's titles in the car; a sync that would remove more than half).
- Out of scope (v1): car copies (mpv on the box plays every phone download, HDR included; a copy
  for Dolby Vision profile 5 only if a real file fails), resumable uploads, streaming from
  Jellyfin to the car over cellular, ASS styling in copies, the Mac and Apple TV apps.

## Capabilities

### New Capabilities

- `car-sync`: keeping the car box's library in step with the iPhone's downloads over the Personal
  Hotspot: finding and pairing the box, what is sent and removed and in which order, what comes
  back, when syncs run, and what the user sees.

### Modified Capabilities

None. Downloads keep their own rules; signing out still removes the phone's downloads (the car is
covered by `car-sync`).

## Impact

- A new Foundation-only package, `Packages/CarSync`: the box contract (types and an HTTP client),
  the sync plan (target set, tombstone deletes, guards, upload order and budget), file naming, and
  the MP4 moov probe. Builds and tests on Linux like JellyfinKit.
- App/Shared/Downloads: tombstones written when a download is deleted (not on sign-out); the
  catalog built from `DownloadRecord`s; car played events fed into `ProgressQueue`.
- App/iOS: a second background `URLSession` for video uploads; the sync coordinator; pairing and
  car states in the Downloads tab; the `SyncToCarIntent` App Intent; reworded
  `NSLocalNetworkUsageDescription`.
- scripts/test-car-box.py: a stateful stub of the box contract for the client and sync tests.
- No new third-party dependency; nothing leaves the phone except to the paired box on its own
  hotspot.
