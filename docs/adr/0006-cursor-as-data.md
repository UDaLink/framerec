# ADR-0006: The cursor is recorded as data, not burned into pixels

- **Status**: Superseded by [ADR-0010](0010-native-cursor-at-capture.md)
- **Date**: 2026-12-12

> **Superseded.** v0.3.0 writes the native pointer at capture time and removes the
> cursor track, the composition pass, and the raw copy. The reasoning below is kept
> for history; see ADR-0010 for the current design.

## Context

Every mainstream recorder has a "show cursor" checkbox that decides, at capture time,
whether `SCStreamConfiguration.showsCursor` is true. That makes the cursor
irreversible: once it is in the pixels, changing its size, hiding it for a client
version, or moving a click highlight is a re-record.

Screen recordings also have an accuracy problem that burned-in cursors cannot fix:
the pointer moves between frames, so a 30 fps capture shows it jumping.

## Decision

Capture with `showsCursor = false` and sample the pointer at 120 Hz into a JSONL
track. Composite with Metal after `stop()` returns, writing `<stem> (cursor).mp4`
next to the clean file. The clean file is always kept — it is what `stop()` resolves
to, so the user has a shareable file immediately.

The track stores absolute global points; `preparation.recordedContentOrigin` maps them
onto the recorded raster so windows and regions composite correctly. Click state is
sampled from `CGEventSource.buttonState`, which needs no Accessibility permission.

## Consequences

- Re-rendering with a different cursor size, or without a cursor, costs one GPU pass.
- The composed file appears seconds after stop rather than instantly; the HUD shows
  progress and the user can start another take meanwhile.
- One extra file per take (a few hundred KB for a long recording).
- If the track is missing (permission revoked mid-take), the clean file is still
  correct and the composition is simply skipped.
