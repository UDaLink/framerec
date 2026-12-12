# ADR-0003: AppKit for the hot path, SwiftUI for the cold paths

- **Status**: Accepted
- **Date**: 2026-12-12

## Context

A menu bar recorder has two very different UIs. The hot path — status item menu, live
HUD, region overlay, countdown — is measured in tens of milliseconds and updates while
video is being encoded. The cold path — settings, history, onboarding — is static
forms that benefit enormously from SwiftUI's layout and state handling.

SwiftUI can do both, but a `MenuBarExtra` menu that rebuilds a view tree on open costs
more than an `NSMenu` that is filled in place, and a HUD that invalidates a SwiftUI
body at 60 Hz competes with the encoder for the main thread.

## Decision

- AppKit, hand-written: `NSStatusItem`, `NSMenu`, the HUD panel, the region overlay,
  the countdown panel.
- SwiftUI: settings, history, onboarding, hosted in `NSWindow` via
  `NSHostingController`.
- The HUD updates three `NSTextField` labels on a 250 ms timer; nothing in the capture
  path pushes to the UI.

## Consequences

- Menu open and HUD cost are flat and predictable.
- Two UI paradigms live in one app; the boundary is the app target, and the UI package
  contains no AppKit panels.
- The design tokens in `FrameRecDesignSystem` are shared, so the two halves look like
  one product rather than two.
