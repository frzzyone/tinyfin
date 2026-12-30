# Tinyfin

![Tinyfin: a tiny, native Jellyfin client for macOS, iOS and Apple TV](docs/images/intro.jpg)

Tinyfin is a small, free app for watching the films and shows on your own
[Jellyfin](https://jellyfin.org) server, on a Mac, an iPhone or an Apple TV.

- **Plays files as they are.** MKV, MP4, MOV, TS and WebM play straight from your server, so most
  files need no converting.
- **Changes quality without stopping.** On a slow connection, pick a lower quality: the film keeps
  playing while the new version loads, then switches over.
- **Good picture and sound.** HDR10, HLG and Dolby Vision (profiles 5 and 8), Dolby Atmos (from Dolby
  Digital Plus tracks), and DTS and TrueHD without the server's help.
- **Watch offline on iPhone.** Download films and episodes; the next episodes of what you're watching
  are kept ready for you on Wi-Fi.
- **Tiny and quiet.** No settings screen, no Tinyfin account, no tracking.

| | |
|---|---|
| ![One keystroke away from where you left off](docs/images/1-home.jpg) | ![Direct play or server transcoding](docs/images/2-player.jpg) |
| ![Your whole library, a keystroke away](docs/images/3-library.jpg) | ![Space for a quick look](docs/images/4-quicklook.jpg) |

Tinyfin is an independent app, not an official Jellyfin product.

## What you need

- A Jellyfin server, version 10.9 or later, that you can sign in to. Tinyfin has no films or shows
  of its own.
- One of: a Mac with macOS 14 Sonoma or later (Apple silicon or Intel), an iPhone with iOS 17 or
  later, or an Apple TV 4K with tvOS 17 or later.

## Get Tinyfin

The current release is 1.5.0, and it's free.

- **iPhone and Apple TV:** [Tinyfin Player on the App Store](https://apps.apple.com/app/id6822798528).
- **Mac:** download `Tinyfin-<version>.dmg` from
  [Releases](https://github.com/frzzyone/tinyfin/releases/latest), open it and drag Tinyfin to
  Applications. It is notarised by Apple. It isn't on the Mac App Store and doesn't update itself;
  new versions appear on that page.

## Good to know

- There is no iPad version.
- Downloads are on iPhone only, over Wi-Fi only.
- Video in formats Tinyfin doesn't decode (VC-1, MPEG-2 or VP9, for example) is converted by your
  server, so it needs to be able to do that.
- Styled subtitles (SSA/ASS) are shown as plain text.

**Coming in 1.5.1**, already in this repository but not in the released apps: preview pictures while
you scrub, Download to phone for a whole series on the Mac, SDH subtitles first on the iPhone, and In the car. They are marked *(1.5.1)*
below.

## Privacy

Tinyfin collects nothing. It talks only to the Jellyfin server you sign in to (and, from 1.5.1, to a
car box you pair with it on your own network): no analytics, no crash reporting, no accounts or
servers of ours. Your sign-in token stays in the device's Keychain and is not synced through iCloud;
preferences stay on the device. What your Jellyfin server records (what you watched, how far) is up to
that server and its administrator. The full policy is in [docs/privacy.md](docs/privacy.md).

# Details and development

To build it you need Xcode 15 or later (CI uses Xcode 16) and
[XcodeGen](https://github.com/yonaskolb/XcodeGen); the tests also need the `ffmpeg` command-line tool.

## Build and run

First time only:

```sh
brew install xcodegen ffmpeg   # XcodeGen makes the project; ffmpeg generates test fixtures
scripts/build-ffmpeg.sh        # builds Vendor/FFmpeg (LGPL, about 10 min the first time, then cached)
```

Then, from Xcode:

```sh
xcodegen generate              # creates TinyJellyfin.xcodeproj (rerun whenever project.yml changes)
open TinyJellyfin.xcodeproj    # then press ⌘R
```

Or from the command line:

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcodebuild -project TinyJellyfin.xcodeproj -scheme TinyJellyfin -configuration Debug build
open ~/Library/Developer/Xcode/DerivedData/TinyJellyfin-*/Build/Products/Debug/Tinyfin.app
```

Use `-configuration Release` and the `Release` folder for an optimised build. Release builds are
signed by your team: put `DEVELOPMENT_TEAM = <your team id>` in `App/Signing.local.xcconfig`
(git-ignored), or pass `CODE_SIGNING_ALLOWED=NO` for an unsigned build.

To hand the Mac app to someone else, use **Product › Archive** in Xcode, then **Distribute App ›
Direct Distribution**: Xcode re-signs it with your Developer ID and has Apple notarise it, so it
opens without a Gatekeeper warning. That needs a paid Apple Developer Program membership.
`scripts/release-mac.sh` does the same from the command line and ends with a notarised
`build/release/Tinyfin-<version>.dmg` (one-time setup in the script's header).

A few things worth knowing:

- **Quit with ⌘Q rather than force-quitting.** On the way out the app tells your server to stop
  transcoding; a killed process leaves the server encoding for nobody.
- **Logs** appear in Xcode's console, or from Terminal:
  `log stream --predicate 'subsystem == "app.tinyjellyfin"' --style compact`.
  They show every request with the server's response time, how each file was opened, and each
  player state change. If the spinner stays up for more than 5 s, the player shows its internal
  state underneath it.
- If `swift` or `xcodebuild` complain about a missing `XCTest` or SDK, `xcode-select -p` is pointing
  at the Command Line Tools: either export `DEVELOPER_DIR` as above or run
  `sudo xcode-select -s /Applications/Xcode.app`.

## iPhone

The iPhone app is the `TinyJellyfinPhone` scheme in the same project. It shares the engine, the
browser models and the sign-in with the Mac app; the screens and the player are its own: tabs for
Home, each library and Search, a detail sheet, and a landscape player (tap for controls, double-tap
the sides to skip, swipe sideways to scrub, swipe up and down for brightness on the left and volume
on the right, pinch or the button to fill or fit, hold for 2×, and a lock against stray touches).

**Downloads**, for watching with no connection: tap Download on a film or an episode. Your server
makes a phone-sized copy (1080p, about 2.5–3.5 GB an hour, your audio track); a file that is
already that small is downloaded as it is. Downloads run in the background on Wi-Fi only and play
in the same player, and where you stop is sent to the server once it can be reached. Finishing a
downloaded episode swaps it for the next one, and Tinyfin keeps the next three episodes of three shows you
are watching and three Continue watching films ready by itself, up to 30 GB. When your server
can't be reached (no connection, or a server only reachable at home), the iPhone browses what it
last loaded: Home leads with the downloads you're in the middle of and the next downloaded
episodes, other titles are dimmed as Not downloaded, and Search finds titles by name; it goes back
to normal by itself once the server answers. Signing out deletes the downloads and the saved pages. *(1.5.1)* Downloads keep the server's preview
pictures, so scrubbing one shows where you are with no connection. On the Mac, Download to
phone in a title's quick look queues it on your server; the phone downloads it the next time it
syncs (when you open it, or in the background when iOS allows). Titles already on the phone show
On phone instead (1.5.0 says iPhone in both places). *(1.5.1)* On a series' page (or its quick look), Download to phone queues the next
three episodes you haven't watched (one in progress first; specials left out), or the first three
again once you've watched them all.

**In the car** *(1.5.1)*: if your car has an Android media box running Tinyfin Car on the same Wi-Fi as your
iPhone (the car's CarPlay Wi-Fi, your iPhone's hotspot, or home), pair it once with the code on the car screen (Downloads shows the box when it finds it). From then
on the car holds what your downloads hold: Tinyfin sends each download as it is, with its
subtitles and poster, when you open the app or from a Sync to Car shortcut (for example, run
"Wait 45 s, then Sync to Car" when the car's Bluetooth connects), and keeps sending with the phone
locked. What you watch in the car reaches your server like any offline viewing. Deleting a
download removes it from the car; signing out doesn't. A title you start in the car before it has
arrived is sent first while Tinyfin is open, and plays as it arrives.

To run it on your phone, put your team in `App/Signing.local.xcconfig` (git-ignored):

```
DEVELOPMENT_TEAM = ABCDE12345
```

then `xcodegen generate`, pick the `TinyJellyfinPhone` scheme and your iPhone in Xcode, and run. FFmpeg
is LGPL-only and dynamically linked, with this repository as the source for rebuilding the app
against another FFmpeg build (see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)). iOS has no audio passthrough, so Dolby Atmos is
played as 5.1/7.1 rather than passed to the receiver; DTS and TrueHD are decoded in the app.

## Apple TV

The Apple TV app is the `TinyJellyfinTV` scheme. Like the iPhone app it shares the engine and the
models; its screens are built for the remote: tabs along the top, Home with the hero and shelves,
title pages with season pills and a row of episodes, library grids, the system search screen, and a full-screen player.

- **Signing in:** type the server address once (the iPhone offers its keyboard), then approve the
  code the TV shows in Jellyfin on your phone or the web (profile › Quick Connect). "Use a password
  instead" is there when Quick Connect is off on the server.
- **The remote:** click or Play/Pause to pause, click left or right for −10 s / +30 s, swipe on the
  touch surface to scrub (click to jump there, Back to cancel), swipe or click down for Subtitles,
  Quality, Audio and Info, Back to leave.
- **Matching the TV:** with *Match Content* (Dynamic Range and Frame Rate) on in the Apple TV's
  Video and Audio settings, the TV switches to the film's frame rate and HDR or Dolby Vision mode
  before playback starts.
- **Top Shelf:** Continue watching and Next up above the app's icon; Play starts the item.
- **Sound:** Dolby Digital Plus (and Atmos in it) goes to the system as on the iPhone; TrueHD and DTS
  are decoded in the app and sent as multichannel PCM, as many channels as the receiver takes.

To run it on your Apple TV, the team in `App/Signing.local.xcconfig` is enough: Xcode registers the
App Group and Keychain group the Top Shelf extension shares with the app. Pair the Apple TV in
Xcode (Window › Devices and Simulators) and pick it as the run destination.

## Tests

```sh
scripts/make-fixtures.sh                          # small test videos, generated with the ffmpeg CLI
swift test --package-path Packages/JellyfinKit    # API client, session, profile and quality logic
swift test --package-path Packages/PlayerCore     # demuxing, HTTP/HLS, decoders; engine tests on macOS
xcodebuild test -project TinyJellyfin.xcodeproj -scheme TinyJellyfin -destination 'platform=macOS'
```

`JellyfinKit` and the portable part of `PlayerCore` also build and test on Linux against the system FFmpeg
(see `.github/workflows/ci.yml`).

## On the Mac

No sidebar: Home and one tab per video library in the top bar. Home leads with where you left
off (Enter resumes it), then Continue watching, Next up, Recently added, and rows that need no
typing: Surprise me (a random unwatched film), Short tonight, Because you watched, Almost done,
a genre of the day, the oldest unplayed titles, a decade of the day. Library tabs open with two of
the day's rows for that library (the ones Home isn't showing first), then one-click filters, a
genre strip and the grid; typing anywhere searches. Space opens a quick look with Play, Start
over and Mark watched; arrows move between rows and titles.

A series opens to one page on every device (on the Mac a click on its poster goes straight there): Resume S2 E4 (or Play S1 E1), Mark watched and the
overview, then a pill for each season (Specials last, a check on the ones you've finished) and that
season's episodes with their stills, progress, time left and a couple of lines of overview. It
opens on the season you're up to, scrolled to the next episode. Choosing an episode opens its
details (the quick look on the Mac, inside the same sheet on the iPhone, its page on Apple TV);
clicking a still plays it straight away, and on Apple TV so does Play/Pause on the remote.

In the Mac player: click to pause, double-click for full screen, swipe sideways with two fingers on a
trackpad to scrub. *(1.5.1)* While you scrub, on any device, a still of where you're heading shows above the bar,
when your server has trickplay pictures for the title (Jellyfin 10.9 and later, a setting on each
library). Keys: Space play/pause, ← → −10 s / +30 s, ↑ ↓ volume, F full screen, M mute,
S next subtitle (then off), 0–9 jump to that tenth of the film, Page Up/Down previous/next chapter,
Tab a menu of the control bar's options. The control bar also has Audio (when there are several
tracks), Chapters (when the server lists them) and the speed (0.75×–2×). In the browser, Page Up/Down
switch tabs.

A game controller works too, as those keys: the d-pad and left stick are the arrows, A (✕) is Return
(open, play/pause), X (□) is Space in the browser (quick look) and F in the player (full screen), Y (△) is Tab (the player's options),
L1/R1 are Page Up/Down (tabs, chapters) and B (○) is Esc, back: out of a quick look, out of full
screen, then out of the player.

## Quality presets

| Option | Max video bitrate | Max height |
|---|---|---|
| Original | uncapped | source |
| 4K 40 Mbps | 40 Mbps | 2160 |
| 1080p 20 Mbps | 20 Mbps | 1080 |
| 1080p 10 Mbps | 10 Mbps | 1080 |
| 720p 4 Mbps | 4 Mbps | 720 |
| 480p 1.5 Mbps | 1.5 Mbps | 480 |
| 360p 720 kbps | 720 kbps | 360 |

Presets taller than the video are hidden. The last choice is remembered per server and used for the next
video; before any choice, playback starts at Original.

The player shows how the stream is delivered:

- **Direct Play** — the file as-is.
- **Direct Stream** — video unchanged; the server converts the container or audio.
- **Transcode** — the server re-encodes the video (a lower preset, an unsupported codec, or image subtitles
  the server hasn't extracted, which it burns in).

## Supported formats

Played locally, without server conversion:

- **Containers:** MKV, WebM, MP4, M4V, MOV, MPEG-TS
- **Video:** H.264, HEVC (8- and 10-bit), AV1 on devices with an AV1 hardware decoder
- **Audio:** AAC, MP3, AC-3, E-AC-3 (incl. Atmos), FLAC, ALAC, Opus, Vorbis, DTS, DTS-HD, TrueHD, PCM
- **Subtitles:** SRT, WebVTT, MP4 timed text, SSA/ASS (shown as plain text); embedded or external.
  Drawn inside the picture (black bars encoded into the frames are detected and skipped), in
  Helvetica Neue sized for the picture. Blu-ray (PGS), DVD and DVB picture subtitles are drawn by
  the app, where the disc places them, so remuxes play as they are. During a transcode the app draws
  the copy the server extracted, so turn on subtitle extraction in Jellyfin; a track without one is
  burnt in.

Anything else (for example VC-1, MPEG-2 or VP9 video) is converted by the server,
because the app only advertises what it can play.

## How it fits together

The behaviour is specified with [OpenSpec](https://github.com/Fission-AI/OpenSpec) in
[`openspec/specs`](openspec/specs) (built as the changes archived in [`openspec/changes/archive`](openspec/changes/archive)).

```
App/Shared               All apps: sign-in, browser, Home and series models, PlaybackController, Now Playing, PiP
App/macOS, App/iOS,      Each app's screens and player
  App/tvOS
App/TopShelf             The Apple TV's Top Shelf extension
Packages/JellyfinKit     Jellyfin API client, session state, DeviceProfile, quality logic (Foundation only)
Packages/PlayerCore      Playback engine
  Core/                  FFmpeg demuxing through URLSession byte sources, audio/subtitle decoding (portable)
  Apple/                 AVSampleBufferDisplayLayer / AudioRenderer / RenderSynchronizer engine (macOS, iOS, tvOS)
scripts/                 FFmpeg build, test fixtures, test HTTP server, icons, the Mac release
```

## Licence and credits

Tinyfin is open source: its own code is under the [MIT licence](LICENSE). FFmpeg keeps its own
licence, the LGPL.

Tinyfin plays files with [FFmpeg](https://ffmpeg.org): it dynamically links an LGPL-only build of FFmpeg. See
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) and `scripts/build-ffmpeg.sh` for the exact version and
configuration.
