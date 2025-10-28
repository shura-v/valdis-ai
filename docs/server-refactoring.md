# Server Runtime Refactoring Plan

## Сформировать RealtimeServerFeature вместо RealtimeServerConnector
- [x] Создать `Valdis/Features/RealtimeServer/RealtimeServerFeature.swift`, перенеся из `Valdis/Features/Realtime/RealtimeServerConnector.swift` всю логику управления состоянием и побочными эффектами в `@Reducer` с `@ObservableState`.
- [x] Заменить `RealtimeServerConnectorCoordinator` на зависимость через `Dependency(\.realtimeServerWorkflow)` и интегрировать state bindings к `AppSettingsFeature` через действия/селекторы, а не через прямой `Store`.
- [x] Обновить `Valdis/ValdisApp.swift` и `Valdis/Core/Composition/AppEnvironmentCoordinator.swift`, чтобы скопить новую фичу, убрав `RealtimeServerConnector` из SwiftUI-иерархии.
- [x] Удалить оставшийся SwiftUI-обёрточный код в `Valdis/Features/Realtime/RealtimeServerConnector.swift` после миграции.

## Переписать RealtimeServerWorkflowRunner и клиентский контракт
- [ ] Обновить `Valdis/Core/Dependencies/RealtimeServerWorkflowClient.swift`, чтобы метод `run` возвращал новые события (например, `RealtimeServerEvent`), устранив `RealtimeServerWorkflowEvent`.
- [ ] Переписать `Valdis/ServerRuntime/RealtimeServerWorkflowRunner.swift`, чтобы он больше не создавал `AsyncStream` поверх событий workflow, а использовал прямую модель результатов (например, async функции `configure/start/stop` с `Result`), согласованную с новой фичей.
- [ ] Синхронизировать типы интентов в `Valdis/Runtime/Intents/ServerIntent.swift`, удалив `RealtimeServerWorkflowStatus` и сопутствующие структуры в пользу нового статуса, который будет храниться в фиче.
- [ ] Обновить вызовы в новой `RealtimeServerFeature` и в зависимых клиентах (например, `Valdis/Features/Setup/Steps/Server/ServerSetupView.swift`) под обновлённый контракт.

## Реструктурировать серверные файлы в отдельный модуль
- [x] Создать каталог `Valdis/ServerRuntime/` (или аналогичное имя) и переместить туда `RealtimeServerManager.swift`, `RealtimeServer.swift`, `RealtimeRoutes.swift`, `RealtimeServerWorkflowRunner.swift`, а также связанные интенты из `Valdis/Runtime/Intents/`.
- [x] Обновить импорты во всех файлах, включая `Valdis/ValdisApp.swift`, `Valdis/Core/Infrastructure/Networking/Realtime/...`, чтобы ссылки указывали на новое расположение.
- [x] При перемещении убедиться, что тестовые таргеты (`ValdisTests/`) используют новые пути; при необходимости обновить схемы и `Package.swift`.
- [x] Добавить краткое описание структуры в `docs/architecture.md`, указав, что все серверные runtime-компоненты живут под новым каталогом.

## Привести тесты и документацию к новой структуре
- [ ] Переписать существующие тесты для `WorkflowRealtimeServerFeature` и `RealtimeServerConnectorCoordinator`, поместив их в `ValdisTests/RealtimeServerFeatureTests.swift`, проверяя новые действия и статусы фичи (см. `docs/tests.md`).
- [ ] Добавить юнит-тесты для новых зависимостей (`RealtimeServerClient` и пр.), имитируя сценарии запуска/остановки/ошибок.
- [x] Обновить ссылки и описания в `docs/architecture.md` и при необходимости в `docs/codestyle.md`, заменив упоминания workflow/коннектора на новую фичу.

