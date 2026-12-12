# FrameRec

**A screen recorder for macOS that treats the cursor as data, not pixels.**

FrameRec records your screen natively — ScreenCaptureKit in, VideoToolbox out — and
keeps everything a recorder usually throws away: the pointer path, a separate
microphone track, a separate camera take. When you stop, you get a clean MP4
immediately and a cursor-composited version seconds later, rendered on the GPU.

No Electron. No editor timeline. No account.

<p align="center">
  <img src="docs/images/onboarding.png" width="380" alt="FrameRec onboarding, showing the three permissions it asks for" />
  <img src="docs/images/settings.png" width="380" alt="FrameRec settings, general tab" />
</p>

---

## Why another recorder

Most recorders make the same three compromises. FrameRec refuses them.

| What most tools do | What FrameRec does |
| --- | --- |
| Burn the cursor into the pixels | Record it as a JSONL track, composite with Metal afterwards — so you can re-render without re-recording |
| Mix system audio into one track | Two independent AAC tracks (system + microphone), each with its own level |
| Keep the file in memory or write it at the end | Fragmented MP4, 1 s fragments, byte offsets in a manifest — a crash costs one second, not the take |
| Ship an Electron shell for the UI | AppKit status item and HUD, SwiftUI only for the cold paths |
| Pre-roll a 5-second countdown you cannot see through | 3-2-1 overlay that is excluded from the capture |

### On the "100×" target

The brief for this project was "100× better performance and interaction than mature
tools". That is not a number anyone can verify across different machines and
different definitions of "better", so the project holds itself to measurable
budgets instead, enforced in CI:

| Budget | Target | Where it is checked |
| --- | --- | --- |
| Cold launch to menu bar | < 250 ms | `Benchmarks` |
| Idle resident memory | < 45 MB | `Benchmarks` |
| Memory growth while recording 1080p60 | < 150 MB | `Benchmarks` |
| CPU while recording 1080p60 | < 8 % of one core | `Benchmarks` |
| First frame latency | < 150 ms | `Benchmarks` |
| UI response to a click | < 50 ms | manual + Instruments |
| Export speed | ≥ 6× realtime | `Benchmarks` |
| Dropped frames, 30 min take | 0 | manifest `stats.droppedFrames` |
| A/V drift over 8 h | < 5 % | manifest fragment timestamps |

The honest summary: an order of magnitude less memory than Electron-based
recorders, and a hot path measurably leaner than native ones that keep a decoded
frame backlog. Every number above is reproducible with `make bench`; if a release
misses one, that is a bug.

## Features (v1)

- **Capture**: full display, single window, or drag-selected region; 30 / 60 / 120 fps
- **Video**: H.264 High by default, HEVC optional (≈35 % smaller); three bitrate tiers
- **Audio**: system audio and microphone as separate tracks; microphone voice
  processing (noise suppression, AGC, echo cancellation) with an off switch
- **Cursor**: recorded off-screen as a time-stamped track, composited later with
  Metal; optional click ripples
- **Camera**: picture-in-picture recorded to its own `.mov`, aligned by timestamp
- **Overlay HUD**: duration, size, bitrate, dropped frames — excluded from the capture
- **Global shortcuts**: `⌃⌥⌘R` record, `⌃⌥⌘P` pause, `⌃⌥⌘4` region, `⌘Esc` cancel. They deliberately avoid the screenshot chords (`⌘⇧3/4/5`) and browser reload (`⌘⇧R`); every binding is editable in Settings → Shortcuts.
- **Crash safety**: fragmented MP4 plus a manifest; interrupted takes are recovered
  and renamed on next launch
- **Export**: MP4 and GIF (12 fps, 720 px wide), plus thumbnails in the history window
- **History**: every take is a folder with its video, cursor track, camera file and
  manifest — portable, greppable, yours

## Install

### Download

Grab the latest `FrameRec-x.y.z.dmg` from
[Releases](https://github.com/udalink/framerec/releases). The build is signed
ad-hoc unless a Developer ID is configured, so on first launch macOS will refuse it:

```sh
xattr -dr com.apple.quarantine /Applications/FrameRec.app
```

Then grant **Screen Recording** in System Settings → Privacy & Security, and
**quit and reopen FrameRec**. macOS applies that permission only to a fresh launch.

### Build from source

```sh
git clone https://github.com/udalink/framerec.git
cd framerec
brew install xcodegen
make bootstrap   # generates FrameRec.xcodeproj from project.yml
make run
```

Requires macOS 14 (Sonoma) or newer and Xcode 16+.

## Using it

FrameRec lives in the menu bar. Click the record icon, or press `⌃⌥⌘R`.

- **Record → Display / Window** picks a target from the live list
- **Record Region…** dims the screen and lets you drag; `Esc` cancels
- While recording, the HUD at the bottom of the screen shows live stats — click
  pause, or stop; both are also in the menu
- When you stop, `<name>.mp4` is final within a second. If the cursor track exists,
  a background Metal pass writes `<name> (cursor).mp4` next to it

Files land in `~/Movies/FrameRec/<timestamp>-<source>/`:

```
2026-12-12-1042-display/
├── recording.json          # manifest: config, stats, fragment offsets
├── 2026-12-12-1042-display.mp4        # share-ready file
├── 2026-12-12-1042-display.cursortrack.jsonl
├── 2026-12-12-1042-display.camera.mov # only if the camera was on
└── raw/                    # the cursor-free original, kept by default
```

## Architecture

Four Swift packages with a one-way dependency graph, so the recorder kernel can be
reused by an editor, a CLI, or another platform:

```
FrameRecUI ──────────────┐
                         ├──> FrameRecPlatformMac ──> FrameRecCore
FrameRecEngine ──────────┘              │
        └───────────────────────────────┘
```

- **FrameRecCore** — models, settings, the recording state machine, and every
  protocol seam. Zero platform frameworks; `make lint` fails the build if AppKit,
  AVFoundation or ScreenCaptureKit ever appear here.
- **FrameRecEngine** — orchestration. Session layout, frame pump, pause-aware
  timestamp folding, bitrate metering, manifest flushing, recovery scanning.
- **FrameRecPlatformMac** — the macOS implementations: ScreenCaptureKit capture,
  AVAudioEngine microphone with voice processing, AVAssetWriter sink, Metal cursor
  compositor, GIF export, Carbon hot keys, permissions.
- **FrameRecUI** — design system plus SwiftUI settings, history and onboarding.

Full detail, including the threading model and the recovery algorithm, is in
[docs/architecture.md](docs/architecture.md). Decisions are recorded as ADRs in
[docs/adr](docs/adr).

### Adding a platform

Implement nine protocols from `FrameRecCore/Contracts` — `CaptureBackend`,
`AudioFrameSource`, `MediaSink`, `Compositor`, `CursorTrackRecorder`,
`CameraRecorder`, `PermissionService`, `DeviceCatalog`, `MonotonicClock` — and wire
them in a `RecordingDependencies` value. The engine, the file format and the
recovery code do not change. That is the whole point of the split.

## Development

```sh
make test     # 43 package tests + app smoke tests
make lint     # layering guards
make bench    # performance budgets
make dmg      # dist/FrameRec-x.y.z.dmg
```

`project.yml` is the only source of truth for the Xcode project;
`FrameRec.xcodeproj` is generated and git-ignored. Add a file, run
`make bootstrap`, and it is in the project.

## Roadmap

- [x] macOS v1 — capture, dual audio, cursor compositing, camera, history
- [ ] Windows backend (`FrameRecPlatformWin`) behind the same protocols
- [ ] Timeline trimming and annotation on top of the engine
- [ ] Sparkle updates, once there is a Developer ID in the loop

## License

Apache-2.0. See [LICENSE](LICENSE).
