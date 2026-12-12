# Changelog

All notable changes to FrameRec are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project adheres to
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.1.2] — 2026-12-12

Second pass on real hardware, driven by the first user report.

### Fixed

- The composited cursor sat away from the real pointer: `cursorScale` was applied
  to the coordinate as well as the sprite, so the default 1.15 put a 4K pointer up
  to ~300 px off toward the bottom-right. Position now uses the display scale
  only; the preference still changes the sprite size
- Writer back-pressure is no longer invisible: frames the encoder refuses,
  appends slower than one frame interval, and the worst append time are logged
  for every take
- Video and audio appends are serialised; concurrent appends could fail the
  writer with AVError -11800 on macOS 27

### Changed

- The floating HUD is now off by default. The toggle remains in Settings → General
- ScreenCaptureKit's queue is five frames deep instead of three, so a compositor
  hiccup does not become a missing frame

### Removed

- Global shortcuts, entirely: the Carbon hot-key centre, the local key monitor,
  the Shortcuts settings tab and the `hotKeys` settings field are gone. Start,
  pause and stop live in the menu bar, and FrameRec no longer registers a chord

## [0.1.1] — 2026-12-12

Live-fire fixes from the first full manual pass on real hardware. See
`docs/manual-test-2026-12-12.md` for the matrix and evidence.

### Fixed

- Microphone track no longer corrupts the MP4: per-buffer duration, block-buffer
  construction, and a manual downmix for 7-channel voice-processed input
- Static regions capture at the requested frame rate; the heartbeat no longer
  stacks duplicates on live frames and stretch the timeline past real time
- 120 fps is clamped to the display refresh rate with an explicit warning
- Composition no longer deadlocks: video is written single-input, audio is remuxed
  in a passthrough export; stalled encoders now fail loudly instead of hanging
- `finish()` refuses to finalise an empty file
- Stopping before the first frame is treated as a cancel and leaves nothing behind
- Release builds are actually optimised (`-O` instead of `-Onone`)
- The region overlay accepts its first click and cannot stack copies
- Camera picture-in-picture appears immediately and stays in sync
- Global shortcuts keep working while FrameRec is the active app, and menu-driven
  start/stop returns focus to the previous app

### Changed

- Default shortcuts are now `⌃⌥⌘R` record, `⌃⌥⌘P` pause, `⌃⌥⌘4` region and
  `⌘Esc` cancel — the old defaults collided with the system screenshot chords and
  Chrome's hard reload
- Voice processing is off by default on macOS 27; see the known limitations

## [0.1.0] — 2026-12-12

The first release. macOS 14+, Apple silicon and Intel.

### Added

- **Capture** — full display, single window, and drag-selected region; 30 / 60 / 120 fps;
  multi-display aware with per-display scale factors
- **Encoding** — fragmented MP4 (1 s fragments), H.264 High by default, HEVC optional,
  no B-frames, low-latency rate control, three bitrate tiers
- **Audio** — system audio and microphone as two independent AAC tracks; microphone
  voice processing (noise suppression, AGC, echo cancellation) with an off switch
- **Cursor** — pointer recorded as a 120 Hz JSONL track instead of being burned into
  the pixels; Metal composition after stop; optional click ripples
- **Camera** — recorded to a separate `.mov` and composited by presentation timestamp
  as a rounded picture-in-picture
- **HUD** — live duration, size, bitrate and dropped-frame count; excluded from capture
- **Menu bar app** — status item with live timer, display/window/region pickers
- **Global shortcuts** — ⌘⇧R, ⌘⇧P, ⌘⇧4, ⌘⇧Esc, rebindable, no Accessibility permission
- **Countdown** — 3-2-1 overlay, also excluded from capture
- **Pause and resume** — pause intervals are folded out of the timeline, so the output
  has no gap and no drift
- **Crash safety** — manifest with fragment byte offsets; interrupted takes are
  truncated at the last complete fragment and recovered on next launch
- **Export** — MP4 and GIF (12 fps, 720 px); thumbnails in the history window
- **History** — every take is a self-contained folder with video, cursor track,
  camera file and manifest
- **Settings** — seven panes, live device enumeration, launch at login
- **Localisation** — English source, complete Simplified Chinese
- **Tooling** — XcodeGen project, layering guard script, CI, DMG pipeline, benchmarks

### Known limitations

- Builds are ad-hoc signed; notarisation requires a Developer ID that this project
  does not have yet
- HEVC output is opt-in because some upload paths still reject it
- The cursor pass runs after stop; there is no live cursor preview
- No Sparkle auto-update in this release

[Unreleased]: https://github.com/udalink/framerec/compare/v0.1.1...HEAD
[0.1.1]: https://github.com/udalink/framerec/releases/tag/v0.1.1
[0.1.0]: https://github.com/udalink/framerec/releases/tag/v0.1.0
