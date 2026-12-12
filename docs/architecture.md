# Architecture

FrameRec is four Swift packages with a strict one-way dependency graph. Everything
in this document follows from a single rule: **a layer may only depend on the layer
to its left.**

```
┌──────────────┐     ┌────────────────────┐     ┌───────────────┐
│ FrameRecUI   │────▶│ FrameRecPlatformMac│────▶│ FrameRecCore  │
└──────────────┘     └────────────────────┘     └───────────────┘
        │                      ▲
        ▼                      │
┌──────────────┐               │
│ FrameRecEngine│──────────────┘
└──────────────┘
```

`FrameRecEngine` knows about `FrameRecCore` and nothing else. `FrameRecUI` may talk to
the engine and to the platform package's non-capture services (settings, permissions),
never to `ScreenCaptureBackend`. The app target is the only place that wires the four
together.

`Scripts/check-core-purity.sh` enforces the left half of the graph mechanically: if
`AppKit`, `SwiftUI`, `AVFoundation`, `ScreenCaptureKit`, `Metal`, `CoreMedia` or
`VideoToolbox` ever appears in `FrameRecCore` or `FrameRecEngine`, CI fails. This is
not stylistic. It is the only thing that keeps a Windows backend possible.

## Packages

### FrameRecCore — vocabulary

Models with no behaviour beyond validation and formatting:

- `FrameTimestamp`, `FrameRate`, `PixelSize`, `PixelRect`, `RegionSelection`
- `CaptureSource` / `CaptureSourceDescription` / `CapturePreparation`
- `RecordingConfiguration` (video, audio, cursor, camera, output) and presets
- `RecordingManifest` (the on-disk sidecar), `RecordingArtifact`, `RecordingStats`
- `CursorTrack` (JSONL codec), `RecordingStateMachine`, `FrameRecError`
- `BitratePolicy`, `DiskBudget`, `FileNaming`, `AppPaths`

Protocol seams live in `Contracts/Backends.swift`:

| Protocol | Responsibility |
| --- | --- |
| `CaptureBackend` | Prepare and start a video stream for one `CaptureSource` |
| `AudioFrameSource` | Microphone capture, already converted to 48 kHz |
| `MediaSink` | Accept timed video and audio frames, own the file |
| `FragmentReporting` | Report byte offsets at each fragment boundary |
| `Compositor` | Burn a cursor track into a finished file |
| `CursorTrackRecorder` | Sample the pointer off-screen |
| `PermissionService` | TCC status and requests |
| `DeviceCatalog` | Enumerate microphones and cameras |
| `MonotonicClock` | Testable time |

`OpaqueSampleBuffer` deserves a note: it is a `FrameBuffer` wrapper around an
`AnyObject`. Core must not import CoreMedia, but the platform sink needs the actual
`CMSampleBuffer` back without a copy. The platform layer stores and retrieves it with
`as!` at the boundary; the engine only ever sees bytes and timestamps.

### FrameRecEngine — orchestration

- `RecordingSessionLayout` — one folder per take; every path derives from `(directory, stem)`
- `SessionStore` — atomic JSON read/write for the manifest
- `FramePump` — rebases the first frame to zero, rejects non-monotonic timestamps, and
  folds paused intervals out of the timeline
- `BitrateMeter` — exponentially smoothed bytes/second for the HUD
- `RecordingCoordinator` — the lifecycle: prepare → countdown → arm → record →
  pause/resume → stop → compose → cancel, plus a 2 s manifest flush
- `RecoveryScanner`, `RecordingLibrary` — startup recovery and the history list

The coordinator is deliberately **not** an actor. Capture callbacks arrive on a
serial queue owned by the backend; pipeline state is guarded by a single
`pipelineLock`; every state transition is published asynchronously on the main queue.
Making it an actor would force `await` into a per-frame path for no safety gain, since
the only shared mutable state is already behind a lock.

### FrameRecPlatformMac — implementations

- `ScreenCaptureBackend` — `SCStream`, BGRA-free 420v output, sRGB, `queueDepth = 5`,
  `showsCursor = false` unless the user asks for burned-in pixels,
  `excludesCurrentProcessAudio = true` so FrameRec never records its own feedback sounds
- `MicrophoneSource` — `AVAudioEngine` input node with `setVoiceProcessingEnabled(true)`
  for noise suppression, AGC and echo cancellation, then `AVAudioConverter` to 48 kHz.
  Voice processing forces mono and rolls off the top end, so it is a toggle, and the
  settings UI says so.
- `AssetWriterSink` — fragmented MP4 (`movieFragmentInterval = 1 s`), H.264 High or
  HEVC, `AVVideoAllowFrameReorderingKey = false` (no B-frames), low-latency rate
  control, two AAC tracks, `CMSampleBufferCreateCopyWithNewTiming` for retiming
  without copying pixels
- `CursorTracker` — 120 Hz polling of `CGEvent(source: nil)?.location` plus
  `CGEventSource.buttonState`; no Accessibility permission required
- `MetalSceneRenderer` / `MetalCursorCompositor` — two pipelines (textured quad,
  ring), premultiplied alpha, `AVAssetReader` → Metal → `AVAssetWriter`, audio passed
  through untouched
- `FrameRecCamera` — `CameraPreviewSession` (AVCaptureSession, 30 fps, 720p / 1080p /
  device maximum, disconnect and reconnect), `CameraWindowController` (a real
  always-on-top `NSPanel` with full-screen, circle and rectangle layouts, drag and
  corner resize), `CameraControlBar` (a separate `sharingType = .none` strip so it
  never enters the recording)
- `FrameRecExport` — GIF (12 fps, 720 px) and thumbnails
- `SystemPermissionService`, `SystemDeviceCatalog`, `SettingsStore`, `LaunchAtLogin`

### FrameRecUI — cold paths only

SwiftUI for settings, history and onboarding; `FrameRecDesignSystem` holds the tokens
so a future platform front-end can share spacing and type rather than copy hex codes.
The hot path — status item, HUD, region overlay, countdown — is AppKit in the app
target, because a menu that opens in 40 ms cannot afford a SwiftUI diff.

## One video frame, end to end

1. `SCStream` delivers a `CMSampleBuffer` on the backend's serial queue.
2. `ScreenCaptureBackend` wraps it in `OpaqueSampleBuffer`, reads its presentation
   timestamp, and calls the coordinator's video closure. No copy.
3. The coordinator takes `pipelineLock`, asks `FramePump` for a normalised frame.
   The pump subtracts the first timestamp, drops anything non-monotonic, and skips
   frames that fall inside a pause.
4. `AssetWriterSink` copies the buffer with new timing (same pixel buffer) and appends
   it. If the writer has not started, this is the frame that starts it — which is what
   makes first-frame latency a single frame time.
5. Every second the writer closes a fragment and reports its byte offset; the
   coordinator records it in the manifest.
6. The HUD reads `statistics` on a 250 ms timer. Nothing in the pipeline pushes to the
   UI, so a slow UI can never stall capture.

Audio follows the same path with one extra rule: audio that arrives before a resume
has settled is queued and released when the new video offset is known, so a pause can
never desynchronise the tracks.

## Pause semantics

`RecordingStateMachine` owns the clock. On pause it stores `recordedDuration` and
clears the resume anchor; on resume it re-anchors. Every emitted timestamp is then
`raw - pausedTotal`, which means the output file has no gap and no drift — pause is
invisible to the player rather than a frozen frame.

## File format

```
recording.json                  manifest, written atomically
<stem>.partial.mp4              the file being written
<stem>.mp4                      the same file, renamed on a clean stop
<stem>.cursortrack.jsonl        one JSON object per sample
<stem> (cursor).mp4             composed result
raw/<stem>.mp4                  the cursor-free original, kept by default
```

Fragmented MP4 is the crash-safety mechanism. A regular MP4 keeps its index
(`moov`) at the end, so a crash leaves an unplayable file. With 1 s fragments,
everything up to the last fragment is already valid, and the manifest's byte offsets
tell recovery exactly where the last complete fragment ends.

Recovery at launch:

1. Scan the recordings root for `recording.json` files with status `recording`.
2. Read the fragment table; find the last fragment whose `byteOffset + duration` is
   consistent.
3. Truncate the partial file to that boundary, rename it to `<stem>.mp4`, mark the
   manifest `interrupted`, and add it to the library with a "recovered" badge.

Empty sessions (created but never armed) are deleted, not presented as failures.

## Cursor pipeline

Recording: `CursorTracker` samples position and button state at 120 Hz on its own
queue and appends `{t, x, y, buttons}` tuples to a JSONL file, flushing every second.
Positions are absolute global screen points; the manifest's
`preparation.recordedContentOrigin` maps them onto the recorded raster, which is why
region and window captures composite correctly.

Composition: `MetalCursorCompositor` reads the raw file with `AVAssetReader`, draws
each frame into a texture, draws the cursor (and an expanding ring on click) on top
with premultiplied alpha, and writes through `AVAssetWriter` with audio passed
through. It runs after Stop, at its own pace, while the user can start another take.

Keeping the cursor out of the pixels is the decision that makes re-rendering, cursor
size changes, and "export a version without the pointer" free instead of a re-record.

## Camera

The camera is a real always-on-top window, not a layer composited after the fact.
ScreenCaptureKit captures the display, so it captures the camera window in place:
one encode, no second file, no timestamp matching, and no way for the overlay to
drift from the screen.

This trades a pipeline contract for a platform view. `CameraSettings` and
`CameraGeometry` in Core own the vocabulary and the math (screen-relative sizes,
circle and rectangle aspect, drag-resize clamping); `FrameRecCamera` owns the
`AVCaptureSession`, the panel, and the control strip. A future platform provides its
own window and its screen-capture API captures it — the engine never learns that a
camera exists.

A few constraints follow from "the window is the recording":

- The camera panel is `sharingType = .readOnly` so ScreenCaptureKit sees it; the
  control strip is `sharingType = .none` so it does not. This is also why the strip is
  a separate panel rather than a subview.
- Resize handles are drawn only outside a live take. They are window content, and
  window content is captured; the crosshair cursor still marks the corners.
- Full screen uses `.statusBar` plus an opaque black backing. `.screenSaver` looked
  correct but starved the encoder: a 32 s take dropped 491 frames. The lower,
  opaque panel dropped none.
- A disconnected camera leaves a placeholder in the panel and keeps recording; the
  preview session retries every two seconds and reattaches without user action.
- Background cursor composition checks a process-wide gate once per frame. When a
  take becomes active, the export blocks between frames, so a new recording never
  competes with the previous take's GPU or encoder.

## Performance techniques worth knowing

- Zero-copy retiming (`CMSampleBufferCreateCopyWithNewTiming`) instead of pixel copies
- No B-frames: encoding latency stays at one frame, which is what keeps first-frame
  and pause response under the interactive budget
- `queueDepth = 5`: enough to absorb a compositor hiccup, small enough that a stalled
  consumer cannot build a 300 MB backlog
- File size cached for 500 ms: `AVAssetWriter` byte counts are expensive to query
- HUD updates at 4 Hz and only touches three labels
- HUD, countdown, region overlay and the camera control strip all set
  `sharingType = .none`, so they are excluded from the capture without a
  window-exclusion list
- Background composition is serialised and gated: no two exports run at once, and a
  live take pauses the export between frames

## Testing

- `FrameRecCore` — state machine transitions (including every illegal transition),
  bitrate policy, cursor track round-trip and binary search, geometry
- `FrameRecEngine` — pause folding, frame pump monotonicity, session layout, manifest
  atomicity, recovery scanner, coordinator lifecycle with fake backends
- `FrameRecMac` — app smoke tests (bundle identity, default configuration)
- `Benchmarks` — launch, idle RSS, CPU during a synthetic 1080p60 encode, export speed

Fakes live next to the tests, not in the packages: `RecordingDependencies` takes
closures, so a test builds a coordinator with a fake capture source and a fake sink
and never touches a screen.

## Extending to another platform

Implement the nine protocols above, put them in `FrameRecPlatformWin`, and construct
`RecordingDependencies` with those factories. The engine, the manifest format, the
recovery algorithm and the cursor track format are all platform-neutral by design.
The only macOS-specific assumption left in Core is that a display identifier is a
`UInt32` — which is also true on Windows, and if it stops being true, it lives in one
struct.
