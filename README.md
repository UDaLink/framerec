# FrameRec

**A screen recorder for macOS that keeps the pointer in the pixels and the editor out of the pipeline.**

FrameRec records natively — ScreenCaptureKit in, VideoToolbox out. The macOS pointer
is captured by the system at the moment of recording, so stopping a take is the last
step: no cursor track to replay, no second encode, no waiting for a composition pass.
An optional click highlight adds a single GPU-drawn ring on frames where you click,
and never becomes a post-production job.

The camera is a real always-on-top window, captured in place. System audio and the
microphone are independent tracks and can be switched during a take.

No Electron. No editor timeline. No account.

<p align="center">
  <img src="docs/images/onboarding.png" width="380" alt="FrameRec onboarding, showing the three permissions it asks for" />
  <img src="docs/images/settings.png" width="380" alt="FrameRec settings, general tab" />
</p>

---

## Why another recorder

Most recorders make the same compromises. FrameRec refuses them.

| What most tools do | What FrameRec does |
| --- | --- |
| Ask a compositor to draw a synthetic pointer after recording | Let ScreenCaptureKit write the **real macOS pointer** into the frame; the file is final when Stop returns |
| Add click effects in an editor | Draw an optional click ring **during capture**, on the GPU, only on the frames that need it |
| Mix system audio into one track | Two independent AAC tracks (system + microphone), switchable while recording; off means no later samples reach the file |
| Keep the file in memory or write it at the end | Fragmented MP4, 1 s fragments, byte offsets in a manifest — a crash costs one second, not the take |
| Ship an Electron shell for the UI | AppKit status item and HUD, SwiftUI only for the cold paths |
| Pre-roll a 5-second countdown you cannot see through | 3-2-1 overlay that is excluded from the capture |

### On the "100×" target

The brief for this project was "100× better performance and interaction than mature
tools". That is not a number anyone can verify across machines and definitions of
"better", so the project holds itself to measurable budgets instead:

| Budget | Target | Where it is checked |
| --- | --- | --- |
| Cold launch to menu bar | < 250 ms | manual timing on a release build |
| Idle resident memory | < 45 MB | `FrameRecBench --live` |
| Memory growth while recording 1080p60 | < 150 MB | `FrameRecBench --live` |
| CPU while recording 1080p60 | < 8 % of one core | `FrameRecBench --live` |
| First frame latency | < 150 ms | app log timestamps |
| UI response to a click | < 50 ms | manual + Instruments |
| Stop-to-file latency | < 1 s | manual + manifest timestamps |
| Dropped frames, 30 min take | 0 | manifest `stats.droppedFrames` |
| A/V drift over 8 h | < 5 % | manifest fragment timestamps |

The honest summary: an order of magnitude less memory than Electron-based
recorders, and a hot path measurably leaner than native ones that keep a decoded
frame backlog. `make bench` covers the micro-benchmarks and the live memory/CPU
sampler; the end-to-end rows are measured on the reference machine and documented
in [docs/benchmarks.md](docs/benchmarks.md). If a release misses a budget, that is
a bug.

## Features (v1)

- **Capture**: full display, single window, or drag-selected region; 30 / 60 / 120 fps
- **Video**: H.264 High by default, HEVC optional (≈35 % smaller); three bitrate tiers
- **Audio**: system audio and microphone as separate tracks; microphone voice
  processing (noise suppression, AGC, echo cancellation) with an off switch. Both
  inputs are permanent menu-bar toggles: they set the next take's default when idle
  and take effect immediately while recording
- **Cursor**: the native macOS pointer is written by ScreenCaptureKit. Optional
  **Click highlights** mode keeps the native pointer and adds one orange ring per
  click, drawn into the outgoing frame by Metal. Available for display and region
  takes; window takes always use the native pointer
- **Camera**: a live, always-on-top camera window captured in place — full screen,
  corner circle, or a resizable rectangle; open or close it at any point during a
  take, and change its layout, size, and aspect ratio live. Mirror, 2 pt white
  border, and a soft shadow are on by default; the camera is off for normal
  recordings unless you ask for it
- **Overlay HUD**: duration, size, bitrate and dropped frames, off by default and
  excluded from the capture; turn it on in Settings → General
- **Only two shortcuts**: `⌘,` for Settings and `⌘Q` for Quit. Everything else lives
  in the menu bar; FrameRec registers no global hot keys and hides system-injected
  shortcuts in Edit
- **Crash safety**: fragmented MP4 plus a manifest; interrupted takes are recovered
  and renamed on next launch
- **Export**: MP4 and GIF (12 fps, 720 px wide), plus thumbnails in the history window
- **History**: every take is a folder with its video and manifest — portable,
  greppable, yours

## Install

### Download

Grab the latest `FrameRec-x.y.z.dmg` from
[Releases](https://github.com/UDaLink/framerec/releases). The build is signed
ad-hoc unless a Developer ID is configured, so on first launch macOS will refuse it:

```sh
xattr -dr com.apple.quarantine /Applications/FrameRec.app
```

Then grant **Screen Recording** in System Settings → Privacy & Security, and
**quit and reopen FrameRec**. macOS applies that permission only to a fresh launch.

### Build from source

```sh
git clone https://github.com/UDaLink/framerec.git
cd framerec
brew install xcodegen
make bootstrap   # generates FrameRec.xcodeproj from project.yml
make run
```

Requires macOS 14 (Sonoma) or newer and Xcode 16+.

## Using it

FrameRec lives in the menu bar. Click the record icon to start.

- **Record → Display / Window** picks a target from the live list
- **Record Camera → Full Screen / Corner Circle / Rectangle** places the real camera
  window first, then starts a display recording. The camera window is captured as
  part of the screen, so there is no second encode and no drift
- **Camera Layout** changes the shape, size (12 / 18 / 25 % presets or a custom
  percentage), and rectangle aspect (16:9, 4:3, 1:1, 9:16, 3:4, free) live, even
  mid-take; the circle stays a circle and both window shapes can be dragged and
  resized
- **Open Camera / Close Camera** in the recording menu toggles the overlay without
  interrupting the take. A small control strip (stop, pause, close, timer) floats
  next to the camera and is excluded from the recording. Window-only recordings do
  not support the camera overlay
- **Record Region** dims the screen and lets you drag; `Esc` cancels. The camera,
  when opened during a region take, stays inside the selected region
- **Open/Close System Audio** and **Open/Close Microphone** sit below the camera
  block. Their labels follow the current state, including mid-take
- If you enable the floating HUD (Settings → General) it shows live stats while
  recording and offers pause and stop; both are always in the menu
- When you stop, `<name>.mp4` is final within a second. There is no background
  cursor pass and no extra raw copy

Files land in `~/Movies/FrameRec/<timestamp>-<source>/`:

```
2026-12-13-1042-display/
├── recording.json                  # manifest: config, stats, fragment offsets
└── 2026-12-13-1042-display.mp4      # share-ready file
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
  timestamp folding, bitrate metering, live audio gating, manifest flushing,
  recovery scanning.
- **FrameRecPlatformMac** — the macOS implementations: ScreenCaptureKit capture,
  AVAudioEngine microphone with voice processing, AVAssetWriter sink, the optional
  Metal click-highlight pass, the live camera window (`FrameRecCamera` target), GIF
  export, permissions.
- **FrameRecUI** — design system plus SwiftUI settings, history and onboarding.

Full detail, including the threading model and the recovery algorithm, is in
[docs/architecture.md](docs/architecture.md). Decisions are recorded as ADRs in
[docs/adr](docs/adr).

### Adding a platform

Implement the seven protocols from `FrameRecCore/Contracts` — `CaptureBackend`,
`AudioFrameSource`, `MediaSink`, `FragmentReporting`, `PermissionService`,
`DeviceCatalog`, `MonotonicClock` — and wire them in a `RecordingDependencies`
value. The engine, the file format and the recovery code do not change. The live
camera overlay is a platform view rather than a capture contract: a Windows backend
would provide its own always-on-top camera window and the same
ScreenCaptureKit-equivalent would capture it.

## Development

```sh
make test     # package tests + app smoke tests
make lint     # layering guards
make bench    # performance budgets
make dmg      # dist/FrameRec-x.y.z.dmg
```

`project.yml` is the only source of truth for the Xcode project;
`FrameRec.xcodeproj` is generated and git-ignored. Add a file, run
`make bootstrap`, and it is in the project.

## Roadmap

- [x] macOS v1 — capture, dual audio, native pointer, optional click highlights,
  live camera, history
- [ ] Windows backend (`FrameRecPlatformWin`) behind the same protocols
- [ ] Timeline trimming and annotation on top of the engine
- [ ] Sparkle updates, once there is a Developer ID in the loop

## License

Apache-2.0. See [LICENSE](LICENSE).
