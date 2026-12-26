# Design

## Decisions

- **The server's sheets, not stills made on the phone.** Decoding the file would work without
  trickplay, but a server's copy has a whole picture only about every 10 s, no finer than the sheets,
  and it costs battery and a second code path. The player's preview code is used unchanged.
- **Files `preview-<width>-<n>.jpg` in the download's folder**, deleted with it.
- **One sheet at a time, stopping at the first that fails**; the next sync goes on from there. A
  title is asked about once per launch when the server has no pictures for it.

## Risks / Trade-offs

- [A sheet missing in the middle] → that stretch scrubs with the time only.
