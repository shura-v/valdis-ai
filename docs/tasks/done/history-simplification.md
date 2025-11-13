## History transport simplification

### Context
History должна жить на том же realtime соединении, что и LLM. Отдельная capability `.history` перетянула в себя дублирование: derive snapshot, отдельный lifecycle, sharing транспорта. Базовая идея — HistoryClient получает `LlmSession` (или его transport) и не управляет подключением самостоятельно.

### Plan
1. **Убрать HistorySession** — `CapabilitySessionRegistry.sessionForHistory` всегда возвращает Shared LLM transport (готово). Структура `HistorySession` стала простым контейнером над транспортом, больше не управляет подключением.
2. **HistoryClient → LlmSession** — HistoryClient и сопутствующие акторы продолжают вызывать `capabilitySessions.withHistorySession`, но теперь этот вызов просто проксит к активной LLM-сессии (shared websocket). Для подписок используем `observeHistory`, чтобы больше не зависеть от фиктивной capability. (готово)
3. **Удалить history capability** *(done)* — `Capability`/`CapabilitySessionSelection` больше не имеют ветки `.history`, `CapabilitySessionRegistry` не держит отдельное состояние и `ensureHistoryConnection` удалён. `observeHistory` теперь читает LLM state напрямую, а `withHistorySession` проксит живую LLM-сессию.
4. **Global state** — UI/клиенты слушают global connection state (LLM) вместо отдельного history state. Исторические UI guard’ы пересматриваются (можно временно сломать).
5. **Docs/changelog** — задокументировать упрощение, описать, что History теперь facet LLM transport.
