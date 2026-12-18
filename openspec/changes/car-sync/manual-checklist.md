# Manual checklist: car-sync

Needs the user's iPhone, the car box (or the tinybox Mac box server on the same network) and the car.

## First, before anything else (task 5.1)

- [x] With the box on the car's Wi-Fi (or the hotspot), a video upload keeps going with the phone
      locked (background session to 192.168.43.x / 172.20.10.x under Local Network privacy). If not, record it in
      design.md: the fallback is foreground uploads.
- [ ] The Local Network prompt appears on the first sync with the app open, and its text mentions
      the car's media box.

## Finding the box in the car

- [ ] With wireless CarPlay running (iPhone on PND_3766) and the box on the same network, the app
      finds the box; note whether by Bonjour or by the Wi-Fi scan (iOS hides the CarPlay network's
      IP in Settings, but the app reads `en0`).
- [ ] With the iPhone's hotspot page open and the box on the hotspot instead, the app still finds it.

## Pairing

- [ ] With Tinyfin Car open on the car screen, Downloads shows "Found your car's media box"; Pair
      shows the code field; the code from the car pairs it, and the first sync starts.
- [ ] With Tinyfin Car closed, Pair says "Open Tinyfin Car on the car screen".
- [ ] Three wrong codes say pairing is locked.

## Sending

- [ ] Each download's row goes Waiting for car → Sending to car n% → In car.
- [ ] The car lists every download with poster and subtitles; subtitles show in the car's player.
- [ ] A second sync sends nothing again.
- [ ] Filling the box (or a small reserve on the Mac box server) shows "Car box is full".

## In the car

- [ ] Shortcuts automation "When <car> Bluetooth connects → Wait 45 s → Sync to Car" (Run
      Immediately) syncs without opening the app; note whether iOS honours the 45 s wait.
- [ ] Wireless CarPlay stays smooth while a video is being sent over the CarPlay unit's Wi-Fi
      (if not, tinybox adds a receive-rate cap on the box).
- [ ] Tapping a title in the car that hasn't arrived, with Tinyfin open: it starts sending within a
      few seconds and plays as it arrives.
- [ ] Watching an episode to the end in the car: after the next sync Jellyfin shows it played,
      Smart Downloads replaces it with the next episode, and the car follows.

## Removing

- [ ] Deleting a download on the phone removes it from the car at the next sync.
- [ ] Signing out and back in leaves the car as it was.
- [ ] Signing in to another server: Downloads offers Replace and the car is untouched until it's
      chosen.
- [ ] Deleting more than half the downloads asks "This would remove N of the M titles in the car".
