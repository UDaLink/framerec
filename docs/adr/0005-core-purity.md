# ADR-0005: FrameRecCore and FrameRecEngine must stay platform-neutral

- **Status**: Accepted
- **Date**: 2026-12-12

## Context

The brief says "macOS first, but leave room for every platform". That sentence is
either an architectural constraint or a wish. In practice, portability dies the first
time someone imports `AppKit` into the model layer to get a nice color, and nobody
notices until a Windows port is attempted.

## Decision

- `FrameRecCore` imports Foundation and nothing else.
- `FrameRecEngine` imports `FrameRecCore` and nothing else.
- Platform specifics enter through protocols in `Core/Contracts/Backends.swift` and
  are constructed in `RecordingDependencies`, a value the app target builds.
- `Scripts/check-core-purity.sh` greps for forbidden imports and dependency
  declarations. It runs in CI and in `make lint`, and it fails the build.

When Core genuinely needs a platform concept (a sample buffer, a display id), it gets
an opaque value type: `OpaqueSampleBuffer` wraps `AnyObject`; `DisplayIdentifier`
wraps a `UInt32`.

## Consequences

- The engine is testable without a display, a microphone or a codec.
- Porting means writing a platform package, not editing the kernel.
- A few types pay a small indirection cost (`OpaqueSampleBuffer`, `PixelPoint` instead
  of `CGPoint`). The capture path does one `as!` per frame at the boundary, which is
  cheaper than the alternative of duplicating the pipeline per platform.
