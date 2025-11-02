# Descriptor-free session pipeline migration

> TODO checklist: отмечаем каждый завершённый пункт галочкой прямо в этом документе.
> Каждое завершённое изменение сопровождаем записью в `changelog.md`.

## Target state
- [ ] `ProviderDescriptor` создаётся и управляется только selection/registry.
- [ ] `CapabilitySessionRegistry` публикует изменение активных провайдеров, хранит метаданные режима и реализует `beforeDisconnect` хук.
- [ ] Фичи и клиенты работают через `CapabilitySessionRegistry`/session API, не конструируют `ProviderDescriptor`, используют свойства сессии (например, `mode`, `requiresConnection`).
- [ ] Setup-UI обновляет selection и читает состояние из registry; временные `SessionsClient` проверки отсутствуют.
- [ ] Один конвейер запуска сессий, без параллельных реализаций после миграции.
- [ ] UI не передаёт `ProviderDescriptor` в инфраструктурные клиенты ни при каких условиях.

## Guiding principles
1. Параллельная реализация допускается только на время миграции и скрывается флагом/инъекцией.
2. Все события смены selection/эвикшены/ручные перезапуски проходят через единый `beforeDisconnect` в registry.
3. Любая логика «ensure/recreate» живёт внутри registry/keep-alive, а не в фичах.
4. После завершения работ старый pipeline удаляется целиком.

## Rollout plan

### Phase 0 – Infrastructure scaffolding
- [x] Добавить в `CapabilitySessionRegistry` публичные уведомления:
  - [x] событие «активный descriptor по capability изменился» (даже если descriptor — временный API);
  - [x] `beforeDisconnect` hook, вызываемый перед клиентским teardown (reset, смена selection, idle eviction).
- [ ] Обновить `ChatClient`, `SessionKeepAliveManager`, history/runtime сервисы, чтобы они слушали эти уведомления, но сохранить текущие ручные вызовы (feature-flag `sessionPipelineV2`).

### Phase 1 – Descriptor push, no UI constructors
- [ ] Провести ревизию зависимостей и заменить в фичах прямые `ProviderDescriptor` конструкции на чтение снапшота из нового события/сервиса.
- [ ] Запретить создание descriptor в UI (lint/checks в ревью): допускается только получение из selection feed или registry.
- [ ] Запретить добавление новых публичных API с параметром `ProviderDescriptor`.
- [ ] Ввести адаптер (`SessionProviderSnapshot`) с безопасными свойствами (`mode`, `requiresRealtime`, `authority`).

### Phase 2 – Setup via selection only
- [ ] Переписать Setup шаги: `Poke/Test` меняют selection, registry пересоздаёт сессии.
- [ ] Удалить/засупрессить `SessionsClient` и любые «временные» сессии, перевести health-checks на чтение состояния из registry/keep-alive.
- [ ] Переключить Setup на новый pipeline под флаг, убедиться, что основной чат продолжает работать.

### Phase 3 – Switch consumers & remove flag
- [ ] Перевести Chat, history, keep-alive на новую реализацию (перестают использовать временные API).
- [ ] Удалить остаточные вызовы `ProviderDescriptor` вне selection/registry.
- [ ] Включить флаг по умолчанию, удалить старый pipeline и дев-конфиги.

### Phase 4 – Cleanup & regression hardening
- [ ] Пройтись по тестам: обновить snapshots, добавить покрытия на `beforeDisconnect` и события смены режима.
- [ ] Удалить ненужные клиенты (`SessionsClient`, временные state поля в фичах).
- [ ] Обновить документацию (architecture, setup guides) по окончательному состоянию.

## Open questions
- Нужно ли ретранслировать `mode` до уровня UI через Dependencies, или достаточно expose на сессии?
- Какой механизм feature-flagging использовать (DependencyValues, build config, runtime toggle)?
- План тестирования при поочередном переводе модулей (интеграционные vs. юнит).
