# Design

## Context

Checked against the public demo (Jellyfin 12.4): the single-item request the player already makes
(`/Items/{id}`) includes `Trickplay`: media source id → width → `{Width, Height, TileWidth,
TileHeight, ThumbnailCount, Interval}`. Width 320, 10×10 tiles, one picture every 10 000 ms, so one
sheet (`/Videos/{id}/Trickplay/{width}/{index}.jpg`) is a 3200×1800 JPEG of about 850 KB covering
about 16 minutes. Sheets need the Authorization header (`api_key` in the URL got 401).

## Goals / Non-Goals

**Goals:** a picture during every scrub on every device when the server has one; no backlog behind a
fast drag; bounded memory.

**Non-Goals:** previews on hover without dragging (the Mac), previews for downloads (the sheets aren't
downloaded), decoding frames from the stream when the server has no trickplay.

## Decisions

- **Which pictures:** the entry for the playing media source, else the first; the smallest width
  (the server's default 320 is enough for a preview, and the cheapest to load).
- **Tile math in JellyfinKit** (`TrickplayInfo.tile(at:)`), pure and tested on Linux: picture
  number = time / interval, clamped to the count; sheet = number / (columns × rows); position in the
  sheet from the remainder.
- **Newest request wins:** one sheet loads at a time; asking for another while one loads only
  replaces the wanted sheet, which loads next. Sweeping across five sheets loads at most the first and
  the last. (FFWD's hover previews lagged a quarter second until it did this.)
- **Memory:** a decoded sheet is 23 MB (3200×1800×4), so at most two stay decoded (the one in use
  and the last); the JPEGs (about 1 MB each) are kept for the playback so going back is a decode, not
  a download. A sheet that failed is not asked for again in that playback. Decoding runs off the
  main thread.
- **Downloads:** the local service has no sheets and says so at once; the player shows no picture.

## Risks / Trade-offs

- A first drag into a new sheet shows no picture until about 1 MB arrives; on a slow link that is
  noticeable. Preloading every sheet at the start would cost several MB per film, most of it never
  looked at.
- Servers with trickplay off are common (it's a per-library setting); they get exactly today's
  behaviour.
