---
name: valdis-tool-runtime
description: Add or evolve a user-facing tool in valdis-swift. Active only when the repository path is inside ~/git/valdis. Use when the task touches tool definition, runtime execution, provider loop integration, distributed client/server execution, skip semantics, or tests for a new tool.
---

# Valdis Tool Runtime

Implement or update a tool by following the existing V2 runtime pattern instead of inventing tool-specific lifecycle rules.

Use this skill only when the current repository is located inside `~/git/valdis`.

## Workflow

1. Read `references/runtime-pattern.md` before editing code.
2. Define the tool in the shared catalog with:
- stable `id` for persistence
- stable runtime `name` for merge/execution
- schema, display text, and system instruction
For Valdis-owned app-local tools, use a model-facing runtime `name` with the `app_` prefix and snake_case only, for example `app_current_date_time`, `app_nearby_places`, or `app_web_search`. Keep the persisted `id` stable and unprefixed when it already exists, such as `current_date_time`, `nearby_places`, or `web_search`. Do not use hyphens in runtime names.
3. Keep availability ownership inside the tool or its thin platform adapter. Lifecycle owners must not decide permission/business availability ad hoc.
4. Keep the tool boundary on the unified outcome contract:
- `success`
- `recoverable(result, appError)`
- `fatal(appError)`
5. Wire execution through the normal runtime path only:
- local tools through the live tool registry/dispatcher
- client-owned remote tools through `tool.execute.request/result/abort`
- no host-side surrogate execution for client-advertised tools
6. Preserve conversation-level skip semantics:
- `conversation.tools.skip` skips tool usage without cancelling inference
- non-skip stop uses request-scoped abort, not tool-specific business fallbacks
7. Add focused tests for:
- schema/catalog wiring
- live dispatch
- outcome mapping
- at least one end-to-end tool loop path
- distributed path if the tool is client-advertised
8. Run `make test`.

## Guardrails

- Treat this skill as inactive outside `~/git/valdis`.
- Do not add tool-specific lifecycle policy to coordinators, facets, or providers.
- Do not reintroduce parallel error contracts next to `AppError`.
- Do not add hidden fallbacks for denied permissions, invalid input, or missing availability.
- Merge/conflict resolution happens by runtime `name`; persistence uses stable `id`.
- Valdis-owned app-local runtime names are `app_`-prefixed snake_case to keep them distinct from MCP/server/client tools.
- If the tool is permission-gated, persisted toggle represents user intent and must not silently roll back.

## References

- Runtime pattern and ownership: `references/runtime-pattern.md`
