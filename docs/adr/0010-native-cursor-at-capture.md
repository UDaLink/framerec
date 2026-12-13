# ADR-0010: The native pointer is written at capture time

- **Status**: Accepted
- **Date**: 2026-12-13
- **Supersedes**: [ADR-0006](0006-cursor-as-data.md)

## Context

ADR-0006 recorded the pointer as a JSONL track and composited it after `stop()`
returned. That made the pointer editable, but it also made every take pay a second
processing tail. A 10-second clip needed roughly 10 seconds of composition; a
30-minute take needed roughly 30 minutes. The user rejected that trade-off: the
common case is "record, stop, share", not "re-render the pointer".

The old compositor also had a known accuracy bug: the synthetic pointer could sit
away from the real click position, especially after scaling.

## Decision

Set `SCStreamConfiguration.showsCursor = true`. ScreenCaptureKit draws the real macOS
pointer — including I-beam, resize, and other system cursors — into the captured
pixels before the frame reaches the encoder. Stopping the stream is the last step.
There is no cursor track, no `MetalCursorCompositor`, no raw copy, and no composed
file.

An optional **Click highlights** mode keeps that native pointer and adds one orange
ring per click. `ClickTracker` samples button transitions at 120 Hz without an event
tap; `ClickHighlightPlanner` maps the display point through the recorded content
origin and scale; `ClickHighlightRenderer` draws the ring with Metal into a pooled
BGRA buffer on frames where a ring is alive. With no ring, the original
`CMSampleBuffer` is passed through untouched. Window takes always use the native
pointer because a screen-space ring would drift when the window moves.

## Consequences

- The MP4 is final when Stop returns; long takes have no post-production tail.
- The pointer is always in the right place because it is the system pointer, not a
  re-drawn sprite.
- Changing pointer size or exporting a pointer-free version is no longer a free
  re-render; those would require a re-record. This is an explicit product trade-off.
- Click highlights add GPU work only on frames that contain a ring. Native mode adds
  no FrameRec cursor work at all.
- The cursor-track model, codec, sidecar file, raw archive, and composition UI are
  removed; settings from 0.2.x migrate to Native.
