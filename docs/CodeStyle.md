# Code Style

## TCA conventions

We are standardizing on [The Composable Architecture (TCA)](https://github.com/pointfreeco/swift-composable-architecture) **version 1.23**. Please make sure any new reducers, stores, or views follow the conventions introduced in this release and its immediate predecessors:

- **Use key-path scoping helpers.** Prefer `scope(state: \.child, action: \.child)` over deprecated case-path operators. This requires marking the action enum with `@CasePathable`.
- **Send actions from the main actor.** When performing async work that feeds actions back into the store, hop onto the main actor before calling `send(_:)` to avoid runtime warnings.
- **Prepare view payloads on the main actor.** If you need to create initial state snapshots for `.task(id:)`, collect them on the main actor before sending them into the store.
- **Adopt modern SwiftUI change handlers.** Use the two-argument `.onChange(of:_:)` closure to access the new value directly instead of re-reading state.
- **Avoid unnecessary main-actor hops for read-only state.** You can safely read observable object properties such as IDs on the current actor when no mutation occurs.

Document any additional migration findings here so we can prevent regressions in future TCA work.
