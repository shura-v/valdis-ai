# Завтра

Создать proposal следующего слоя:

```text
$openspec-propose add-mcp-tool-preferences
```

Вспомнить:

- Завершённый слой source/inspection/OAuth закоммичен как `15e4d0d4` и архивирован в `2026-08-26-simplify-mcp-tool-sources`.
- Следующий слой — Phase 2: хранение per-tool enable/disable preferences по стабильному ключу `serverName + toolName`, tool toggles, enabled-count summary и вычисление effective local tool set.
- `tools/call` и интеграция в inference/tool loop остаются за границей этого change; это Phase 3.
- `docs/tasks/mcp.md` всё ещё ссылается на удалённые `MCPServersClient` и `MCPServerSession`; новый proposal строить на `MCPToolSource*` boundary.
