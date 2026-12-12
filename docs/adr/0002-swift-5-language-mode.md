# ADR-0002: Swift 5 language mode, tools-version 6.0

- **Status**: Accepted
- **Date**: 2026-12-12

## Context

All four packages declare `// swift-tools-version: 6.0`, which makes Swift 6 strict
concurrency available. The capture path is built from callback APIs that predate
`Sendable`: `SCStreamOutput`, `AVCaptureVideoDataOutputSampleBufferDelegate`,
`AVAudioEngine` tap blocks, `DispatchSourceTimer` handlers. None of them can be
retrofit cleanly, and the frame path is intentionally synchronous behind a lock.

Under Swift 6 mode, every one of those callbacks needs an `@unchecked Sendable`
wrapper or a hop through an actor. Both add noise to a path where the actual
concurrency argument is "one serial queue, one lock, proven by tests".

## Decision

Every target sets `swiftSettings: [.swiftLanguageMode(.v5)]`. The project keeps Swift
6 tooling, strict concurrency *off*, and gets Sendable right at the seams that matter:
`FrameTimestamp`, buffers and error types are `Sendable` values; reference types are
explicitly confined to one queue and documented as such.

## Consequences

- The capture path stays readable; no `@unchecked Sendable` confetti.
- Adopting Swift 6 mode later is a per-target migration, not a rewrite.
- Reviewers must reason about queue confinement by hand. The coordinator's header
  comment states the rule, and `pipelineLock` is the single piece of shared state.
