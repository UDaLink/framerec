# Changelog

All notable changes to FrameRec are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project adheres to
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.3.0] — 2026-12-13

Cursor capture becomes a capture-time concern instead of a post-production job.

### Changed

- **The native macOS pointer is written into the pixels by ScreenCaptureKit**
  (`showsCursor = true`). Stopping a take is now the last step; there is no
  cursor track to replay, no Metal composition pass, and no extra copy of the
  raw video. A 10-second clip is ready in 10 seconds of recording, not 10
  seconds of recording plus 10 seconds of processing
- **Optional click highlights are drawn during capture** on the GPU, and only
  on frames that actually contain a ring. The system pointer keeps its native
  size and shape; the ring is only present in the finished video. Available for
  full-display and region takes; window takes always use the native pointer
  because a screen-space ring would drift when the window moves
- The Cursor settings page now offers **Native** and **Click highlights**
  modes. `Compose after recording`, `Keep the raw capture`, pointer scaling and
  the cursor sidecar have been removed, along with every History action and
  manifest field that referenced them

### Added

- **System audio** and **microphone** are now permanent status-menu items,
  directly below the camera-layout block. In idle they change the default for
  the next take; during a take they switch the live pipeline immediately. The
  labels reflect the current state, and system audio can be enabled halfway
  through a take without restarting the video stream

### Fixed

- Closing the microphone or system audio from the status menu now takes effect at
  the writer, not just in settings: the gate closes inside the pipeline lock, a
  microphone source is stopped synchronously, and every in-flight callback is
  counted as dropped. Reopening a track resumes only that track. The manifest
  gains an `audioRoute` record with per-track counters and switch events, and the
  menu checkmark reflects the live gate. Changes made from the Settings window
  are reconciled with an active take through the same path
- Restored only the two macOS conventions: `⌘,` for Settings and `⌘Q` for Quit.
  The system-injected Edit > Dictation item is hidden so no other shortcut is
  advertised
- Settings from 0.2.x migrate to schema 2 instead of being discarded: the old
  cursor-track options map to **Native**, and recording folders, camera, audio
  and video choices are preserved
- A take that never enables any audio input finishes with a video-only file
  and no empty audio tracks
- Click highlights land on the click for region and secondary-display takes:
  the tracker stores global display points and the planner subtracts the
  recorded content origin once
- Changing audio from the status menu while the settings window is open no
  longer gets overwritten by the next unrelated settings edit; the window now
  follows external changes instead of saving a stale copy

## [0.2.1] — 2026-12-12

A menu-bar polish pass driven by real-device testing.

### Fixed

- Opening Settings, History or onboarding no longer leaves FrameRec as an
  accessory app with no working menu bar. FrameRec becomes active for the
  lifetime of the window and returns to menu-bar-only mode when the last window
  closes
- The application now has a complete main menu (FrameRec, File, Edit, Window,
  Help) instead of only the application name. Settings, History and region
  recording are reachable from it
- Menu titles no longer use an ellipsis: `Record Region…`, `History…`,
  `Settings…` and `Custom…` now read `Record Region`, `History`, `Settings` and
  `Custom Size`. The old labels were widely mistaken for truncated text
- System-injected Edit menu items such as dictation and emoji carry shortcuts;
  they are hidden so FrameRec keeps its no-shortcut promise

### Changed

- The status menu puts **Record** and **Record Region** above the camera items;
  **Record Camera** and **Camera Layout** moved below the divider. Recording is
  the primary action, camera layouts are secondary
- Settings and History temporarily show a Dock icon while open; it disappears
  when the last window closes

## [0.2.0] — 2026-12-12

The camera becomes part of the screen instead of a post-production layer.

### Added

- **Record Camera** menu with three live layouts: full screen, corner circle, and
  rectangle. The camera is a real always-on-top window, captured by ScreenCaptureKit
  in place — one encode, no sidecar track, no post composite
- Menu bar **Camera Layout** controls for shape, size (small / medium / large or a
  custom percentage), and rectangle aspect (16:9, 4:3, 1:1, 9:16, 3:4, free). All
  changes apply live, including mid-take
- A draggable, resizable camera window. The circle stays 1:1, the rectangle follows
  its selected aspect (or free resize), and both are clamped to the recorded screen
  or region. A corner drag writes the new relative size back to settings
- A floating control strip next to the camera with stop, pause/resume, close, and a
  timer. It is a separate `sharingType = .none` panel, so it never enters the file
- Explicit **Open Camera / Close Camera** during a recording; the menu disables the
  camera for window-only captures
- Settings → Camera: auto-open on recording (off by default), device selection,
  default layout, quality (720p / 1080p / device maximum; 1080p30 by default),
  mirroring, 2 pt white border, and shadow
- Camera windows use the bottom-right of the selected display, or the bottom-right
  inside a region selection, with a 24 pt margin
- A disconnected camera leaves a localized placeholder and keeps the screen
  recording running; the preview session retries every two seconds and reattaches
- Background cursor composition yields to a live take: a process-wide gate pauses
  the export between frames, and only one export runs at a time

### Changed

- The camera is no longer recorded to `<stem>.camera.mov`; old recordings remain
  readable, and new takes produce one video file
- `MetalCursorCompositor` no longer reads or draws camera frames; the screen frame
  is the only source
- Full screen camera uses an opaque `.statusBar` panel. `.screenSaver` looked right
  but starved the encoder: a 32 s take dropped 491 frames; the new panel dropped 0
- All menu key equivalents, including `⌘Q` and `⌘,`, are gone. FrameRec responds to
  no in-app shortcuts and registers no global hot keys
- Camera device discovery falls back to `AVCaptureDevice.default(for:)`, so a camera
  present at launch is not missed by an empty discovery session
- Camera menu and settings strings are localized in Simplified Chinese, including
  the rectangle aspect label `Free` → `自由`

### Fixed

- Resize handles no longer leak into a recording; they are hidden while a take is
  active
- A tiny region no longer produces a camera rectangle wider or taller than the
  recorded pixels
- Stopping one take while starting another no longer lets the previous take's
  composition steal encoder capacity from the new recording
- A failed camera reconnect now keeps retrying instead of silently stopping after
  the first attempt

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

[0.3.0]: https://github.com/udalink/framerec/compare/v0.2.1...v0.3.0
[0.2.1]: https://github.com/udalink/framerec/releases/tag/v0.2.1
[0.1.1]: https://github.com/udalink/framerec/releases/tag/v0.1.1
[0.1.0]: https://github.com/udalink/framerec/releases/tag/v0.1.0
