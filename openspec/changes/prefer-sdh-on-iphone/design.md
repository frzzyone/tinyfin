# Design

- **Jellyfin stays in charge.** The app never chooses the language or whether subtitles show; it only
  swaps the pick for its SDH sibling. No setting is added.
- **Never from text to pictures.** A picture track in a transcode shows only once the server has
  extracted it, which can take minutes, or burnt in; a text pick stays when only a picture SDH exists.
- **The offline pick repeats the server's rule** (`MediaStreamSelector`, read in Jellyfin's source on
  2026-12-30) at play time, and the record keeps the pick it came with. Jellyfin's memory of the
  track last used for a title is not repeated offline.
- **A copy's tracks are all files beside it**, so in the Default mode, which counts external tracks,
  the pick made at the download stands.
- **The swap isn't reported.** Jellyfin remembers the track reported for a title and offers it to every
  device, so until the user chooses a track the reports name the server's own pick.
