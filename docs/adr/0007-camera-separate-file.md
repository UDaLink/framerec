# ADR-0007: The camera is a separate file, composited offline

- **Status**: Superseded by [ADR-0009](0009-live-camera-window.md)
- **Date**: 2026-12-12

> **Superseded.** v0.2.0 replaced the sidecar file and offline composite with a
> real camera window captured by ScreenCaptureKit. The reasoning below is kept for
> history; see ADR-0009 for the current design.

## Context

A camera overlay is the one feature where live compositing looks tempting: draw the
camera into the screen frame, write one file, done. It is also the feature most likely
to break a recording. Live compositing adds a second capture session's pacing to the
screen pipeline, needs a Metal pass per frame on the capture queue, and makes the
output depend on whether the camera dropped a frame.

## Decision

`CameraFileRecorder` writes the camera to `<stem>.camera.mov` through
`AVCaptureMovieFileOutput`, with its own timestamps. `MetalCursorCompositor` pulls
camera frames by presentation timestamp while it walks the screen timeline and draws
the rounded picture-in-picture.

The camera file is kept alongside the recording, so the overlay can be re-rendered
with a different corner, size, or shape without a re-record.

## Consequences

- The screen pipeline never waits on the camera.
- Alignment is exact even when the camera drops frames, because frames are matched by
  timestamp rather than by index.
- Two files per take instead of one; the composed output merges them.
- `AVCaptureMovieFileOutput` caps the camera at the device's own format, which is
  fine for a picture-in-picture and avoids a second encoder in the hot path.
