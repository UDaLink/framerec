# ADR-0001: Record architecture decisions

- **Status**: Accepted
- **Date**: 2026-12-12

## Context

FrameRec is meant to be an open-source project that other people extend, including on
platforms the author does not own. Most of the expensive decisions in this codebase —
the package split, the file format, the hybrid UI — are cheap to make once and
expensive to reverse. Without a written trail, contributors will re-litigate them by
accident.

## Decision

Every decision that constrains future work gets a file in `docs/adr/`, numbered, with
four sections: status, context, decision, consequences. Decisions are not edited after
acceptance; they are superseded by a later ADR that links back.

## Consequences

- The cost of a design change is visible before it is made.
- Reviewers can object to a decision at the level it was made, not in a line comment.
- Small, reversible choices (naming, formatting) stay out of ADRs on purpose.
