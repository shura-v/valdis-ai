# Server Runtime Refactoring Plan

## Сформировать RealtimeServerFeature вместо RealtimeServerConnector
- [x] Создать `Valdis/Features/RealtimeServer/RealtimeServerFeature.swift`, перенеся из `Valdis/Features/Realtime/RealtimeServerConnector.swift` всю логику управления состоянием и побочными эффектами в `@Reducer` с `@ObservableState`.
- [x] Заменить `RealtimeServerConnectorCoordinator` на зависимость через `Dependency(\.realtimeServerWorkflow)` и интегрировать state bindings к `AppSettingsFeature` через действия/селекторы, а не через прямой `Store`.
- [x] Обновить `Valdis/ValdisApp.swift` и `Valdis/Core/Composition/AppEnvironmentCoordinator.swift`, чтобы скопить новую фичу, убрав `RealtimeServerConnector` из SwiftUI-иерархии.
- [x] Удалить оставшийся SwiftUI-обёрточный код в `Valdis/Features/Realtime/RealtimeServerConnector.swift` после миграции.

## Переписать RealtimeServerWorkflowRunner и клиентский контракт
- [x] Обновить `Valdis/Core/Dependencies/RealtimeServerWorkflowClient.swift`, чтобы вместо потока событий экспонировать операции `configure`, `start`, `stop` и `shutdown`, каждая из которых возвращает `RealtimeServerEvent`.
  - `RealtimeServerEvent.configured(RealtimeServerConfiguration)` сигнализирует о применении настроек.
  - `RealtimeServerEvent.started(RealtimeServerEndpoint)` сообщает о запущенном сервере и выдаёт подключаемый endpoint.
  - `RealtimeServerEvent.stopped` фиксирует остановку сервера (как штатную, так и после отмены).
  - `RealtimeServerEvent.failed(RealtimeServerError)` инкапсулирует ошибки раннера с деталями (сообщение, attemptedPort, код/домен).
- [x] Переписать `Valdis/ServerRuntime/RealtimeServerWorkflowRunner.swift`, чтобы отказаться от `AsyncStream` и работать через прямые async-операции `configure/start/stop/shutdown`, согласованные с новой фичей.
- [x] Синхронизировать клиентские вызовы и хранение статуса: переходы сервера теперь управляются состоянием `RealtimeServerFeature` без дополнительного DTO-слоя.
- [x] Обновить вызовы в новой `RealtimeServerFeature` и в зависимых клиентах (например, `Valdis/Features/Setup/Steps/Server/ServerSetupView.swift`) под обновлённый контракт.

## Реструктурировать серверные файлы в отдельный модуль
- [x] Создать каталог `Valdis/ServerRuntime/` (или аналогичное имя) и переместить туда `RealtimeServerManager.swift`, `RealtimeServer.swift`, `RealtimeRoutes.swift` и `RealtimeServerWorkflowRunner.swift`.
- [x] Обновить импорты во всех файлах, включая `Valdis/ValdisApp.swift`, `Valdis/Core/Infrastructure/Networking/Realtime/...`, чтобы ссылки указывали на новое расположение.
- [x] При перемещении убедиться, что тестовые таргеты (`ValdisTests/`) используют новые пути; при необходимости обновить схемы и `Package.swift`.
- [x] Добавить краткое описание структуры в `docs/architecture.md`, указав, что все серверные runtime-компоненты живут под новым каталогом.

## Привести тесты и документацию к новой структуре
- [x] Переписать существующие тесты для `WorkflowRealtimeServerFeature` и `RealtimeServerConnectorCoordinator`, поместив их в `ValdisTests/RealtimeServerFeatureTests.swift`, проверяя новые действия и статусы фичи (см. `docs/tests.md`).
- [x] Добавить юнит-тесты для новых зависимостей (`RealtimeServerClient` и пр.), имитируя сценарии запуска/остановки/ошибок.
- [x] Обновить ссылки и описания в `docs/architecture.md` и при необходимости в `docs/codestyle.md`, заменив упоминания workflow/коннектора на новую фичу.

## Ретро
- Новый раннер `RealtimeServerWorkflowRunner` выполняет конфигурацию и запуск напрямую через async-операции без промежуточного `AsyncStream`. [Исходный код](../../Valdis/ServerRuntime/RealtimeServerWorkflowRunner.swift)
- Клиент `RealtimeServerWorkflowClient` теперь консолидирует переходы через `configure/start/stop/shutdown` и возвращает унифицированные `RealtimeServerEvent`. [Исходный код](../../Valdis/Core/Dependencies/RealtimeServerWorkflowClient.swift)
- Покрывающие тесты (`RealtimeServerFeatureTests`) проверяют переходы и обработку ошибок новой фичи. [Исходный код](../../ValdisTests/RealtimeServerFeatureTests.swift)

