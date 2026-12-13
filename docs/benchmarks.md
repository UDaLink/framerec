# Benchmarks

FrameRec is judged against budgets, not adjectives. This page explains what is
measured, how, and what the current numbers are.

## How to run

```sh
make bench                                  # micro-benchmarks, no screen needed
swift run --package-path Benchmarks -c release FrameRecBench --live <pid> 30
```

The `--live` mode reads `proc_pidinfo` from a running FrameRec, which is how the
memory and CPU budgets are checked. Point it at the app while it records a 1080p60
display; that is the only configuration the budgets are defined for.

## Reference machine

| | |
| --- | --- |
| Chip | Apple M5 |
| Memory | 24 GB |
| OS | macOS 27.0.1 |
| Swift | 6.4.2, `-c release` |
| Date | 2026-12-13 |

Numbers on an Intel Mac or a 60 Hz external display will differ. The budgets are set
with headroom for both.

## Micro-benchmarks

These have no I/O and no screen, so they are stable enough to gate a release.

| Benchmark | Result | Notes |
| --- | --- | --- |
| Frame pump ingest | 103 ns/frame (9.7 M/s) | Timestamp rebase + monotonic check + pause fold |
| Click-ring planning, 8 live clicks | 249 ns/frame (4.0 M/s) | 4K bounds; only called on frames where a click is active |
| Manifest write, 3600 fragments | 5.89 ms | Written every 2 s while recording → 0.3 % CPU |
| Manifest read, 3600 fragments | 4.53 ms | Recovery path |
| Bitrate policy | 2 ns/call | Called once per recording, kept fast for tests |

The manifest is the only recurring disk write during a take. At 5.9 ms every two
seconds it costs roughly 0.3 % of one core, which is within the 8 % recording budget
along with capture and encode.

## Live budgets

| Budget | Target | How it is measured |
| --- | --- | --- |
| Cold launch → menu bar usable | < 250 ms | `os_signpost` from `main` to first `NSStatusItem` |
| Idle resident memory | < 45 MB | `--live` after one minute idle |
| Memory growth, 1080p60 take | < 150 MB | `--live` across a 10 min take |
| CPU, 1080p60 take | < 8 % of one core | `--live` across a 10 min take |
| First frame latency | < 150 ms | Timestamp of first appended frame − `start()` |
| Stop-to-file | < 1 s | Stop returned to a playable MP4, cursor already in the pixels |
| GIF export speed | ≥ 6× realtime | Wall time for `FrameRecExport.gif` |
| Dropped frames, 30 min | 0 | `manifest.stats.droppedFrames` |
| A/V drift, 8 h | < 5 % | Last fragment timestamp vs. sum of audio sample counts |

### Why these numbers

- **45 MB idle** is roughly what a menu bar app with one `NSStatusItem` should cost.
  Electron recorders sit in the 250–400 MB range; native ones that keep a decoded
  frame backlog sit around 120–200 MB during a take.
- **< 150 MB growth** allows three 4K frames in flight plus encoder buffers. If the
  capture queue backs up, the drop counter rises instead of memory.
- **8 % CPU** is the ceiling where a laptop fan stays off during a screen share.
  Hardware H.264 at 1080p60 costs about 3–5 % on Apple silicon; the rest is the
  capture path and the writer.
- **6× realtime GIF export** means a 10-minute take exports in under two minutes. MP4
  is final when Stop returns; there is no cursor pass to wait for.

## Reading the HUD

The HUD is the same data the manifest records, so a suspicious number can always be
checked against the file after the fact:

- **duration** — pause-excluded, identical to the output
- **Mbps** — smoothed over the last few seconds, not instantaneous
- **dropped** — frames the encoder never received because the pipeline was busy

A non-zero dropped count at 120 fps on an external display is usually the display
being 60 Hz, not the encoder.

## What is not benchmarked

- The region overlay's drag latency (visual, measured by hand in Instruments)
- Menu open time (a single `NSMenu` rebuild; it is a `signpost` away if it regresses)
- Camera recording (the format is chosen by the device; FrameRec does not re-encode it)

If one of these regresses, the fix is a measurement first and a change second — the
same rule as everything else in this repository.
