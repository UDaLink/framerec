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

## Known limitations (unchanged or accepted)

- Ad-hoc signing: Gatekeeper still asks for confirmation on first launch.
- Voice processing (noise suppression / AGC / echo cancellation) is off by default:
  on macOS 27 the 7-channel spatial input triggers CoreAudio downlink I/O faults
  after about a minute. The downmix keeps the track valid, but the fault storm is
  not something to ship enabled.
- The composed video keeps the source's variable frame rate (typically 57–60 fps
  for a 60 Hz panel); there is no frame-rate conversion.
- Composition is roughly real-time on this machine for 4K takes; a 103 s take needs
  about two minutes.
- Shortcuts can still be swallowed by an app that owns the same chord; the binding
  is editable in Settings → Shortcuts.
