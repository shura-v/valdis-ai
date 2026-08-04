---
name: valdis-tests
description: Add, repair, or review tests in valdis-swift using the repository's Swift 6, XCTest, TCA TestStore, async stream, cancellation, and lifecycle conventions. Use for focused regression tests, test-client design, concurrency diagnostics in tests, hanging or flaky tests, and review feedback involving ValdisTests.
---

# Valdis Tests

Follow the repository test contract instead of introducing test-local concurrency patterns.

## Workflow

1. Read `docs/tests.md` completely before editing tests.
2. Inspect the production boundary and the nearest tests for the established fixture and cleanup pattern.
3. Name the observable behavior the test protects before choosing its synchronization mechanism.
4. Make the smallest focused test change and keep production changes outside the test fix unless the failure proves they are required.
5. Review cancellation, cleanup, and Swift 6 `Sendable` boundaries before handing off.

## Deterministic async tests

- Use `TestClock` when production accepts a clock.
- Use `XCTestExpectation` with an explicit short timeout for callback-style observation.
- Bound every iterator, stream, polling loop, and condition wait. A regression must fail the test instead of hanging it.
- Simulate stalled work with a cancellable operation, then cancel and await its task during cleanup.
- Finish streams and release continuations; cancel collectors after the required observation.
- Avoid long wall-clock sleeps as the observation mechanism. A long cancellable sleep is acceptable only as the stalled fixture when a separate bounded expectation controls the test.

## Swift 6 and TCA

- Keep shared mutable test state in a private actor or `LockedValue`.
- Never mutate captured variables from `@Sendable` closures.
- Extract awaited values into local constants before `XCTAssert*`.
- Use `TestStore` dependencies with deterministic `.noop`, `.spy`, or focused inline clients; do not access live network, disk, or real time.
- Assert reducer state transitions and emitted actions separately from runtime integration behavior.

## Lifecycle coverage

- Test success, failure, cancellation, and teardown only when each protects an observable contract.
- Await owned-task termination after cancellation.
- Verify sessions, processes, streams, and continuations are released on every exit path.
- Keep failure diagnostics scoped to the boundary under test.

## Verification boundary

- Do not run tests, `xcodebuild`, `make test`, `make stest`, or another build command unless the user explicitly asks during the current step.
- When explicitly asked, prefer `make test` or the requested focused `xcodebuild` invocation; do not substitute `swift test`.
- Always report which tests were changed and whether they were run.
