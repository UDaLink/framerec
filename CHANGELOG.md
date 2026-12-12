# Changelog

All notable changes to FrameRec are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project adheres to
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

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

[Unreleased]: https://github.com/udalink/framerec/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/udalink/framerec/releases/tag/v0.1.0
