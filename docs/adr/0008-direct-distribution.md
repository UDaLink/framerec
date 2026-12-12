# ADR-0008: Direct distribution, no Mac App Store

- **Status**: Accepted
- **Date**: 2026-12-12

## Context

The App Store requires the sandbox. Screen recording under the sandbox is possible
through `SCContentSharingPicker`, but it constrains what a recorder can do: no
arbitrary output folders without user-selected bookmarks, no launch-at-login without
a helper, and a review process that has historically been hostile to screen capture.

## Decision

Distribute a signed DMG through GitHub Releases. Keep the app non-sandboxed. Provide
an ad-hoc signing path so contributors can build and run without an Apple developer
account, and a Developer ID + notarisation path (`Scripts/make-dmg.sh`) that activates
automatically when credentials are present.

## Consequences

- Full filesystem access for output directories, no bookmark plumbing.
- Users must clear the quarantine attribute after downloading an unsigned build; the
  README documents the one-line `xattr` command.
- No Sparkle auto-update in v1; it needs a signed feed and a Developer ID.
- If a Developer ID is added later, notarisation is a workflow change, not a code
  change.
