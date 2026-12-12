# Contributing

Thanks for taking the time. FrameRec is intentionally small; the fastest way to get a
change merged is to respect the two rules below.

## The two rules

1. **The dependency graph only points one way.** `FrameRecCore` ← `FrameRecEngine` ←
   `FrameRecPlatformMac` ← app. `FrameRecCore` and `FrameRecEngine` may not import
   AppKit, SwiftUI, AVFoundation, ScreenCaptureKit, Metal or CoreMedia. `make lint`
   enforces this; a PR that needs an exception is a design discussion, not a code
   review.
2. **A performance claim needs a measurement.** If a change is justified by speed,
   include the before/after from `make bench` or `--live`. "Feels faster" is not a
   review comment, in either direction.

## Getting set up

```sh
brew install xcodegen
make bootstrap
make test
make run
```

`FrameRec.xcodeproj` is generated. Never edit it, never commit it — add files to
`project.yml` or to the folder it globs and re-run `make bootstrap`.

## Layout

| Path | What belongs here |
| --- | --- |
| `Packages/FrameRecCore` | Models, settings, state machine, protocols. No platform imports. |
| `Packages/FrameRecEngine` | Orchestration, file layout, recovery. Depends on Core only. |
| `Packages/FrameRecPlatformMac` | macOS implementations, one target per capability. |
| `Packages/FrameRecUI` | Design tokens and SwiftUI cold paths. |
| `Apps/FrameRecMac` | AppKit shell: status item, HUD, overlays, wiring. |
| `Benchmarks` | The measurement harness. |
| `Scripts` | Build and release helpers. |
| `docs` | Architecture and ADRs. |

If you are unsure where something goes, read `docs/architecture.md` first. If it still
is not obvious, open an issue — the answer usually means a new protocol in Core rather
than a new import in the engine.

## Code style

- Swift 5 language mode, 4-space indent, 120-column soft limit.
- Comments explain *why*, not *what*. A comment that restates the line below it gets
  deleted in review.
- Public API in packages gets a doc comment with a sentence about the failure mode,
  not just a noun phrase.
- No force unwraps outside `#if DEBUG` or a documented boundary (`OpaqueSampleBuffer`
  is the one sanctioned `as!`; it is commented as such).
- UI strings are localisable from day one: `Text("literal")` in SwiftUI,
  `L("literal")` in AppKit, and a `zh-Hans` entry in `Localizable.xcstrings`.

## Pull requests

- One concern per PR. A refactor plus a feature is two PRs.
- Include the command you ran to verify the change. For capture changes, say which
  macOS version, which display, and whether the take had dropped frames.
- Update `CHANGELOG.md` under `[Unreleased]` for anything user-visible.
- Architectural changes need an ADR in `docs/adr/`, numbered, with the four sections.
  Supersede rather than edit an accepted ADR.

## Reporting bugs

The most useful bug report for a recorder includes:

- macOS version and Mac model
- `recording.json` from the affected take (it contains the configuration, stats and
  fragment table, and no personal data beyond the window title you recorded)
- whether the file was recovered after a crash, and what the HUD showed

Screen recordings themselves are usually not needed and often contain private
material — do not attach them unless asked.

## License

By contributing you agree that your work is licensed under Apache-2.0, as described in
[LICENSE](LICENSE).
