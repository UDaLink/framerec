# Manual test report — 2026-12-12

First full end-to-end pass on real hardware: the shipped app installed at
`/Applications/FrameRec.app`, driven through its real menu bar item, global
shortcuts, ScreenCaptureKit, CoreAudio, the built-in camera and the compositor.
Every defect found here was fixed in the same session and re-verified before the
next run.

## Environment

| | |
| --- | --- |
| Machine | MacBook Air (Apple M5, 10 cores, 24 GB) |
| Display | 3420 × 2224 @ 60 Hz, Retina 2× |
| OS | macOS 27.0.1 (26A…, build 27B52 shown by Xcode 27.2) |
| Build | Release, `-O`, ad-hoc signed with the local `PinShot Local` identity |
| Bundle | `io.github.udalink.FrameRec` |
| Output root | `~/Movies/FrameRec/` |

## Matrix and results

| # | Case | Result | Evidence |
| --- | --- | --- | --- |
| 1 | Full display 60 fps + camera + system audio + microphone | Pass | 5.93 s take, 3420 × 2224 @ 60.0, 3 tracks, PiP bottom-right, `cameraFrames=86`, camera offset 3.085 s |
| 2 | HEVC 30 fps | Pass | `hvc1 3420 × 2224 @ 29.8`, 4.93 s, 3 tracks |
| 3 | 120 fps request on a 60 Hz panel | Pass | Clamped to 60 fps with an explicit warning; valid 4.23 s file |
| 4 | Region capture | Pass | 700 × 500 pt → 1400 × 1000 px, 8.2 s, composed file with audio |
| 5 | Single-window capture | Pass | 1480 × 1428 @ 57.6 |
| 6 | Pause / resume | Pass | 9.1 s wall clock, 4.0 s paused, output 4.97 s (pause folded out) |
| 7 | Cancel while recording | Pass | No folder left behind, state returns to idle |
| 8 | `kill -9` mid-recording | Pass | Partial truncated at last fragment, recovered to playable `.mp4` on relaunch |
| 9 | Microphone picking up real sound | Pass | Mic track peak 0.07–0.27 while playing audio out loud |
| 10 | Global shortcuts | Pass with caveat | `⌃⌥⌘R` start/stop, `⌃⌥⌘P` pause/resume, `⌘Esc` cancel, `⌃⌥⌘4` region; see limitations |
| 11 | Long take (103 s) | Pass after fix | 6854 frames, 53 MB raw, composed 114.2 s with 3 tracks |
| 12 | GIF export from history | Pass | 2.6 MB GIF written next to the take |

## Defects found and fixed in this session

Each item was reproduced on the installed app, fixed in source, rebuilt, re-signed,
re-installed and re-tested.

1. **Microphone track corrupted the whole MP4.** `CMSampleBufferCreate` was given
   `duration = 1/sampleRate` while the buffer held N samples, so PTS values
   overlapped and the AAC track was invalid (`-11800`, `-17913`). Duration is now
   `frameLength/sampleRate`.
2. **`CMSampleBufferSetDataBufferFromAudioBufferList` returns `-12731` on macOS 27.**
   Replaced with a `CMBlockBuffer` built by copying each `AudioBuffer`.
3. **`mDataByteSize` is capacity, not length.** Byte counts now come from
   `frameLength * 4 * channels`, with a per-buffer path for non-interleaved audio.
4. **Voice processing delivers 7-channel spatial audio.** `AVAudioConverter` silently
   produced garbage; a manual downmix to mono now runs first and bypasses the
   converter. Raw output from a VP session carries a valid mic track.
5. **120 fps produced a 14 KB empty MP4.** Frame rate is clamped to the display's
   refresh rate with a user-visible warning.
6. **Static regions recorded at ~1 fps.** ScreenCaptureKit only emits `.complete`
   when pixels change; a cadence timer now re-emits the last sample buffer. The
   heartbeat only fires when no live frame arrived in the interval — an earlier
   version stacked duplicates on top of real frames and stretched a 103 s take to
   114 s of video.
7. **Region overlay ignored the first click.** Missing `acceptsFirstMouse`, plus
   `present()` could stack six overlays. Both fixed.
8. **Composition hung or crashed with three audio tracks.** Several iterations:
   independent readers blocked each other, `requestMediaDataWhenReady` +
   `markAsFinished` crashed inside the callback on macOS 27. The final design
   writes a single-input video file and remuxes the original audio tracks with a
   passthrough export.
9. **Long takes stalled the composer.** A multi-input writer stops granting
   capacity once video runs ahead of the slowest audio track; a 4K take stalled at
   ~60 s with the writer still reporting `.writing`. The single-input design above
   removes the interlock, and a stall watchdog now fails loudly instead of
   spinning forever.
10. **Finish could finalise an empty file.** `AssetWriterSink.finish()` now requires
    at least one frame and re-opens the result through `AVURLAsset`.
11. **Stopping before the first frame was reported as a failure.** A double tap of
    the stop shortcut left a zero-length partial and a red error. It is now treated
    as a cancelled take and cleans up after itself.
12. **Release was built at `-Onone`.** The optimisation level is now configuration
    scoped; Release is `-O`.
13. **Global shortcuts died while FrameRec was the active app.** Carbon hot keys
    are not delivered to the active application; a local key monitor covers that
    state, and a menu-driven start/stop hands focus back.
14. **Default shortcuts collided with the system and with Chrome.** `⌘⇧4` is the
    system screenshot chord and `⌘⇧R` is Chrome's hard reload, so the defaults are
    now `⌃⌥⌘R` / `⌃⌥⌘P` / `⌃⌥⌘4`, all rebindable.

## Evidence

Output folder after a take — compressed video, cursor track, GIF export, raw copy
and manifest:

![Output folder](images/manual-2026-12-12/output-folder.png)

Settings and history windows:

![Settings](images/manual-2026-12-12/settings.png)

![History](images/manual-2026-12-12/history.png)

Technical frames only; no camera footage or faces are included in this report.

## Round 2 — 2026-12-12 (v0.1.2)

The first user report asked for three changes and reported a fourth problem:
HUD on by default, global shortcuts, "the picture stutters when I move the mouse",
and a composited cursor that does not sit on the real pointer.

### Cursor position

Controlled take: the pointer was parked at `(400, 300)` pt, then moved to
`(1200, 800)` pt and held. Frames pulled from the composed MP4 put the arrow tip
at `(801, 600)` and `(2400, 1599)` px — within one pixel of the point coordinates
times 2. Before the fix the same setup drew the pointer at 1.15× the coordinate
(`(920, 690)` and `(2760, 1840)` px), because `cursorScale` was multiplied into
the position as well as the sprite.

### HUD and shortcuts

- With a fresh settings file, and with an upgraded one, no floating panel appears
  while recording; the menu bar indicator still does. The switch in
  Settings → General remains and turns it back on.
- `⌃⌥⌘R` posted at the HID tap while idle produced no state change and no log
  line. Settings now has six tabs — General, Video, Audio, Cursor, Camera, About —
  and no Shortcuts tab. The Carbon hot-key centre is gone from the binary.

### Capture cadence under mouse movement

| Condition | Frames / second |
|---|---|
| 4K display, static, cursor track on | 57.7 |
| 4K display, synthetic 120 Hz pointer motion | 57.9 |
| 4K display, 60 fps canvas, HUD on | 57.7 |
| 4K display, cursor track off | 57.9 |

Encoder side: `writerNotReadyDrops=0`, slowest append 1.4 ms, so the writer is not
dropping frames. The missing 3.7 % is ScreenCaptureKit delivery on this machine;
the same number appears with the app's cursor tracker, HUD and encoder all
disarmed. Remaining timestamp steps are 33 ms (two-frame holds); no gap exceeds
50 ms.

A constant-frame-rate experiment that repeated the previous frame into each hole
was **reverted**: VideoToolbox rejected the resulting stream with
`AVError -11800` on macOS 27. Serialising video and audio appends and counting
writer refusals stayed in.

## Known limitations (unchanged or accepted)

- Ad-hoc signing: Gatekeeper still asks for confirmation on first launch.
- Voice processing (noise suppression / AGC / echo cancellation) is off by default:
  on macOS 27 the 7-channel spatial input triggers CoreAudio downlink I/O faults
  after about a minute. The downmix keeps the track valid, but the fault storm is
  not something to ship enabled.
- ScreenCaptureKit delivers ~57.8 fps for a 60 fps request on this 4K panel; the
  composed video keeps that cadence (no frame-rate conversion or duplication).
- Composition is roughly real-time on this machine for 4K takes; a 103 s take needs
  about two minutes.

## Round 3 — 2026-12-12 (v0.2.0 camera)

The v0.2 pass replaced the offline camera composite with a live camera window. All
cases below ran on the installed `/Applications/FrameRec.app`, through the real menu
bar item and ScreenCaptureKit. The camera feed itself is not included in this report;
screenshots were taken outside the camera area or cropped to settings UI.

### Matrix

| # | Case | Result | Evidence |
| --- | --- | --- | --- |
| 1 | Corner circle, default medium | Pass | 200 × 200 pt at the bottom-right with a 24 pt margin; live preview, mirror, 2 pt white border, shadow; camera visible in raw and composed frames |
| 2 | Drag the circle | Pass | Window moved from (1486, 888) to (1186, 588); the control strip followed from (1477, 834) to (1177, 800) |
| 3 | Resize the circle | Pass | Corner drag 200 → 296 pt, still a perfect circle; control strip followed; menu showed `Custom… (27%)` |
| 4 | Size preset “Large” while live | Pass | 296 → 278 pt with the window centre preserved (old centre 1334, 640; new 1195, 501 + 139) instead of snapping back to the corner |
| 5 | Rectangle 16:9 / 9:16 / 3:4 | Pass | 599 × 337, 599 × 1064 (right edge, strip moved to the left at 857, 549), and 599 × 798; border and shadow intact |
| 6 | Full screen camera | Pass | 1710 × 1112 at (0, 0), covers menu bar and Dock; 27 s take with `writerNotReadyDrops=0` after switching from `.screenSaver` to opaque `.statusBar` |
| 7 | Camera appears before the countdown | Pass | With `countdownSeconds=3`, the 200 × 200 window existed within 1 s while the 240 × 200 countdown panel was still visible; `preparing/recording` only arrived after 3 s |
| 8 | Normal display recording, auto-open off | Pass | No camera window in the process window list; 9.717 s take, `writerNotReadyDrops=0` |
| 9 | Region recording, camera opened mid-take | Pass | Selection (400, 300)–(1100, 850), camera 282 × 502 at (793, 324), entirely inside the selection; raw 1400 × 1100 @ 58 fps, `writerNotReadyDrops=0` |
| 10 | Window-only recording | Pass | **Open Camera** is disabled in the menu and no camera window appears; the take records and stops normally |
| 11 | No menu shortcuts | Pass | AX dump of every menu item: no `AXMenuItemCmdChar` or glyph; every item is constructed with `keyEquivalent: ""` |
| 12 | Cursor movement while recording | Pass | 16 s display take with the pointer moved continuously on a Lissajous path; `writerNotReadyDrops=0`, `slowAppends=0`, `maxAppend=1.5 ms` |
| 13 | Composition vs. a new take | Pass | A 13.967 s take's composition paused while a 22.167 s camera take ran; it resumed after the stop (compose ended 10.7 s later). The live take reported `writerNotReadyDrops=0` |
| 14 | Control strip is not captured | Pass | `sharingType = .none`; frames pulled from the take show the camera but not the strip, including when the strip overlaps the camera edge |
| 15 | Pause / resume from the control strip | Pass | Physical click at (1539, 777) changed the log from `paused` to `recording` without activating FrameRec |
| 16 | Settings and menu localization | Pass | Camera page, layout names, aspect names including `自由`, quality, appearance, and error strings are Chinese; screenshot below |
| 19 | Full-screen control strip placement | Pass | Control strip at top centre (218 × 42 at 746, 12) above the opaque full-screen camera; excluded from capture |
| 17 | Reconnect after a camera failure | Not physically tested | `CameraPreviewSession` re-arms its 2 s timer after a failed retry; the path is code-reviewed; no physical unplug was available on this machine |
| 18 | Camera permission denied / no camera | Not physically simulated | Preflight paths are code-reviewed: permission request then Settings help; empty catalog alerts and does not start a take |

### Settings

![Camera settings, Simplified Chinese](images/manual-2026-12-12/camera-settings.png)

### Notes

- The system’s purple screen-recording capsule in the menu bar is still captured; it
  is system UI and cannot be excluded by an app.
- Full screen camera at a 60 fps recording encodes 30 fps camera content at 60 fps.
  It is visually correct; whether to force 30 fps for full screen is left open for a
  future pass.
- The camera window is intentionally not draggable in full screen mode; circle and
  rectangle layouts are draggable and resizable.
