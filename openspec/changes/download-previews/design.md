# Design

## Decisions

- **The server's sheets, not stills made on the phone.** Decoding the file would work without
  trickplay, but a server's copy has a whole picture only about every 10 s, no finer than the sheets,
  and it costs battery and a second code path. The player's preview code is used unchanged.
- **Files `preview-<width>-<n>.jpg` in the download's folder**, deleted with it.
- **Their own pass, beside the downloads**, started when downloads start, finish or sync: a film's
  sheets are megabytes, and neither the next download nor the sync waits for them. The pass ends when
  the server can't be reached. A title the server refuses or has no pictures for is left until the
  app starts again. Only an image is kept, not a Wi-Fi login page.

## Risks / Trade-offs

- [A sheet missing in the middle] → that stretch scrubs with the time only.
