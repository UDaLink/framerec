# ADR-0009: The camera is a live window, captured in place

- **Status**: Accepted
- **Date**: 2026-12-12
- **Supersedes**: [ADR-0007](0007-camera-separate-file.md)

## Context

ADR-0007 recorded the camera to a sidecar `.mov` and composited it into the screen
recording afterwards. That protected the screen pipeline from camera pacing, but it
made the camera a post-production decision: the user only saw the final position and
size after the take, and changing the layout meant another render.

The v0.2 brief asks for the opposite interaction. The camera should appear in a real
window the moment it is turned on; the user should see exactly what will be recorded,
drag and resize it, switch between full screen, circle, and rectangle layouts during
a take, and open or close it at any time. The recording must still be a single file
with no post composite.

## Decision

The camera is an always-on-top `NSPanel` owned by `FrameRecCamera`, backed by an
`AVCaptureVideoPreviewLayer` and an `AVCaptureSession`. ScreenCaptureKit captures the
display, so the camera window is captured in place. There is no camera track, no
camera file, and no camera pass in `MetalCursorCompositor`.

`CameraSettings` and `CameraGeometry` stay in Core because layout, sizing, aspect
ratio, and drag-resize clamping are platform-neutral. The panel, preview session, and
control strip are macOS platform code; another platform supplies its own window and
lets its screen-capture API capture it.

The control strip is a separate `NSPanel` with `sharingType = .none`. `sharingType`
applies per window, not per subview, so a strip inside the camera panel would be
recorded. Full screen uses `.statusBar` and an opaque backing; `.screenSaver` caused
severe encoder back-pressure (491 dropped frames in 32 s).

## Consequences

- What the user arranges is exactly what is recorded. No alignment step, no second
  encode, no drift.
- Layout, size, aspect, open, and close are live operations; during a take they are
  menu actions and window drags, not render settings.
- The camera is only available for display and region captures. A window-only capture
  has no screen rectangle to place it in, so the menu disables the camera there.
- The camera panel is part of the captured scene, so editing affordances (resize
  handles) are hidden while recording. The control strip is the only camera UI that
  is guaranteed not to be captured.
- A disconnected camera leaves a localized placeholder in the panel while the screen
  recording continues. The preview session retries every two seconds.
- The pipeline no longer has a `CameraRecorder` protocol. The trade is deliberate:
  the camera is a view, not a media source, and a Windows implementation can follow
  the same shape without changing the engine.
