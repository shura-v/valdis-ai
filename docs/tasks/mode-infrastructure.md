# Дорожка 1: инфраструктура режимов и capability-флагов

## Цели
- Жёстко разграничить два режима (`serverBacked` и не server-backed) в клиентской конфигурации, используя уже существующий `connectionType` текущего `ProviderInstance.llm` в `RoleSelection` как канонический флаг.
- Передавать выбранный режим вниз по слоям (`chatSelection`, `LlmCapabilityFactory`, фасеты сообщений/бесед) без отдельного capability `.history`.
- Обновить запуск `ChatConversationFeature`, чтобы он учитывал режим при старте сессии и подготовке временных сущностей.

## Основные шаги
1. **Инвентаризация текущих флагов подключения**
   - [x] Проверить, где сегодня читается `connectionType` и какие значения реально используются.
     - Доменные слои (`ProviderInstance`, `ProviderDescriptor`) вычисляют транспорт из `ProviderKind` и ветвятся только на `.serverBacked` против `.http`/`.onDevice`, одновременно выводя `conversationAuthority`. 【F:Valdis/Core/Domain/Models/ProviderInstance.swift†L10-L110】【F:Valdis/Core/v2/Providers/ProviderDescriptor.swift†L10-L83】
     - Инфраструктура исполнения (`TransportFactory`, `SelectionChangeMonitor`) инициализирует очереди/сбросы лишь для трёх сценариев (`.serverBacked`, `.http`, `.onDevice`). 【F:Valdis/Core/v2/Transports/TransportFactory.swift†L4-L78】【F:Valdis/Core/Presentation/Selection/SelectionChangeMonitor.swift†L35-L144】
   - [x] Зафиксировать единый источник истины: `RoleSelection.ProviderInstance.llm.connectionType`.
   - [x] Определить места, где используется capability `.history`, и подготовить замену на чтение `connectionType`.
     - Исторический поток остаётся отдельным дочерним редьюсером (`ChatRootFeature` → `ChatShellPrototype`), который подключается и сбрасывается при серверном авторитете. 【F:Valdis/Features/ChatRoot/ChatRootFeature.swift†L262-L373】【F:Valdis/Core/v2/ChatShell/ChatShellPrototype.swift†L43-L333】
     - Подготовка синка (`SelectionChangeMonitor`, `HistorySyncStateClient`, `HistoryProviderFactory`) уже гейтится по `connectionType`, поэтому следующий шаг — передавать `conversationAuthority` вниз и отказаться от capability-флага при конфигурации этих зависимостей. 【F:Valdis/Core/Presentation/Selection/SelectionChangeMonitor.swift†L35-L144】【F:Valdis/Core/v2/Dependencies/HistorySyncStateClient.swift†L150-L260】【F:Valdis/Core/v2/Dependencies/HistoryProviderFactory.swift†L5-L32】

2. **Расширение `chatSelection`**
   - [x] Расширить `SelectionContext`, чтобы он публиковал вычисленный `conversationAuthority` рядом с текущими снапшотами и провайдерами, а `SelectionContextProvider.sync()` заполнял это поле при каждой синхронизации выбора.【F:Valdis/Core/Presentation/Selection/SelectionContext.swift†L18-L26】【F:Valdis/Core/Presentation/Selection/SelectionContextProvider.swift†L98-L158】
   - [x] Дополнить `ChatSelectionClient` передачей лёгкого DTO, где одновременно доступны `RoleSelectionSnapshot` и `ProviderDescriptor.conversationAuthority`, чтобы редьюсеры могли считывать режим через клиент вместо capability `.history`.【F:Valdis/Core/Dependencies/ChatSelectionClient.swift†L10-L87】【F:Valdis/Core/v2/Providers/ProviderDescriptor.swift†L10-L83】
   - [x] Перевести `SelectionChangeMonitor` на потребление опубликованного `conversationAuthority`, устранив дублирование вычислений и подготовив инфраструктуру к дальнейшей передаче режима вниз по стеку.【F:Valdis/Core/Presentation/Selection/SelectionChangeMonitor.swift†L18-L132】

3. **Актуализация `LlmCapabilityFactory`**
   - [x] Прокинуть флаг авторитета до capability фасетов (`conversationsFacet`, `messageFacet`).【F:Valdis/Core/v2/Sessions/Llm/LlmSession.swift†L7-L119】【F:Valdis/Core/v2/Capabilities/ServerBackedLlmCapability.swift†L96-L155】
   - [x] Выбрать реализацию фасетов по режиму, сохранив обратную совместимость со старым поведением и устранив проверки на `.history`.【F:Valdis/Core/v2/Capabilities/LlmCapabilityFactory.swift†L1-L88】

4. **Инициализация `ChatConversationFeature`**
   - [x] При старте сессии учитывать режим: в локальном варианте — не создавать очередей команд; в server-backed — сохранять текущие гарантии по temp-объектам.【F:Valdis/Features/ChatConversation/ChatConversationFeature.swift†L200-L366】
   - [x] Проверить, что состояние экрана (индикаторы синка, ошибки) зависит от режима, а смешанные сценарии блокируются.【F:Valdis/Features/ChatRoot/ChatRootFeature.swift†L200-L440】

5. **Валидация вью-моделей и зависимых модулей**
   - [x] Убедиться, что UI не предоставляет действий, несовместимых с активным режимом.【F:Valdis/Features/ChatConversation/ChatConversationFeature.swift†L200-L720】
   - [x] Скорректировать тестовые заглушки, чтобы они умели возвращать режим авторитета из `connectionType` и больше не ожидали capability `.history`.【F:ValdisTests/SelectionChangeMonitorTests.swift†L1-L118】【F:ValdisTests/v2/Chat/ChatConversationFeatureTests.swift†L1-L1002】【F:ValdisTests/v2/Root/ChatRootSessionCoordinatorTests.swift†L1-L456】

## Проверки готовности
- Выбор провайдера и запуск беседы в обоих режимах проходит без ветвлений по «истории/инференсу» вне централизованного флага.
- Логи/телеметрия содержат идентификатор режима для диагностики.
- Автотесты покрывают переключение режимов и гарантируют, что смешанный режим недоступен.

## Контекст от владельца
1. **Совместимость legacy `.history`:** проект ещё не в продакшене, поэтому временную совместимость можно не поддерживать — capability допустимо выпилить сразу вместе с миграцией на `connectionType`.
2. **Telemetry/analytics:** использовать стандартный `Logging` из Swift с понятными событиями и metadata; на данном этапе достаточно логов, интеграцию с Sentry и аналитику можно добавить позже.
3. **Тестовая инфраструктура:** изучить существующие тесты (особенно Vapor-компоненты); транспорты пока не тестируем, поэтому приоритет — актуализировать имеющиеся сценарии под новый флаг режима.
