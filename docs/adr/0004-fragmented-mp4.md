# ADR-0004: Fragmented MP4 with a one-second fragment interval

- **Status**: Accepted
- **Date**: 2026-12-12

## Context

A screen recording is the kind of file a user cannot recreate: the demo that only
happens once, the bug that takes twenty minutes to reproduce. A recorder that loses
the whole take because the app crashed, the battery died, or the encoder stalled has
failed at the only job that matters.

A regular MP4 writes its index (`moov`) at the end. Until then the file is
unplayable, and recovery tools have to guess at the sample table.

## Decision

Write fragmented MP4 (`movieFragmentInterval = 1 s`). Every second, the writer emits
a `moof`/`mdat` pair that is independently parseable. The coordinator records each
fragment's byte offset and duration in `recording.json`.

On a clean stop the file is renamed from `.partial.mp4` to `.mp4`. On a crash, the
recovery scanner truncates at the last complete fragment and marks the manifest
`interrupted`.

## Consequences

- A crash costs at most one second of footage, and recovery takes milliseconds
  because it reads the manifest instead of parsing the file.
- fMP4 is slightly less compatible with very old players and some upload pipelines.
  H.264 High is kept as the default for that reason; HEVC is opt-in.
- Fragment boundaries add a small overhead (~0.1%) to file size. Accepted.
