# Phase 6 — Bidirectional history reconcile

> **Scope.** Расширяем temp-first синхронизацию, добавляя `reconcile(up)` между
> `hydrate` и `flush`, чтобы локальные черновики поднимались на сервер до
> возобновления подписки. Стартуем от состояния, зафиксированного в
> [`docs/done/v2-phase5.md`](../done/v2-phase5.md) и
> [`docs/done/v2-phase5-preparation.md`](../done/v2-phase5-preparation.md).

## Цели

1. **Reconcile до подписки.** Root-редьюсер и `SelectionChangeMonitor`
   инициируют `reconcile(up)` перед `flush`, чтобы локальные create/edit/delete
   уходили в `ConversationOperationQueue` с клиентскими идентификаторами.
   Повторные триггеры не дублируют операции и не нарушают порядок
   `attach → hydrate → reconcile(up) → flush → subscribe`.
2. **Идемпотентный diff.** Инфраструктура сравнения `Temp + Durable`
   проекций использует детерминированные ключи (`updatedAt`, `id`) и исключает
   повторную отправку тех же изменений при переиспользовании курсора.
3. **Наблюдаемость.** Логи/метрики фиксируют длительность reconcile,
   количество поднятых операций и warn-сообщения при конфликтах, сохраняя
   требования `-warn-concurrency` и структуру логов из Phase 5.

## План работ

1. **Обновить Root boot sequence**
   - В `ChatRootFeature` добавить вызов `reconcile(up)` между `hydrate` и `flush`,
     сохранив общий оркестратор `SessionCoordinator` и повторное использование
     `CancelID.history`.
   - Дополнить `RootFlushSubscribeIntegrationTests` сценарием, проверяющим новую
     последовательность и отсутствие подписки до завершения reconcile.
2. **Selection-triggered reconcile**
   - Расширить `SelectionChangeMonitor` и `SelectionContextProvider`, чтобы при
     смене провайдера или history-режима они инициировали reconcile и ожидали
     завершения перед `flush`.
   - Покрыть тестами: локальные правки поднимаются ровно один раз, курсор не
     отматывается, а повторный `reload` не запускает второй reconcile поверх
     активного.
3. **Diff & queue plumbing**
   - В `ConversationOperationQueue` и связанных клиентах реализовать маппинг
     diff-а в операции (`conversation.create`, `message.edit`, ...), добавив
     контекст для повторной подачи после сбоев.
   - Добавить телеметрию `reconcile_start/success/failure` и счётчики поднятых
     операций. Проверить, что `HistorySyncStateClient` продвигает курсор только
     после успешного flush, а reconcile не меняет `sync/state.json` напрямую.

## Acceptance checklist

- [ ] Root интеграционный тест подтверждает
      `attach → hydrate → reconcile(up) → flush → subscribe` и повторный запуск
      после ошибок.
- [ ] Selection/History юнит-тесты покрывают одноразовый подъём локальных diff-ов
      и гарантируют отсутствие повторной отправки.
- [ ] Логи и метрики фиксируют длительность и объём reconcile, предупреждения
      не деградируют в шум.
- [ ] Документация: обновлённые схемы в `docs/architecture.md` и
      `docs/inference.md` описывают новый шаг.

## Ограничения

- Не меняем UI и список бесед — только бэкграунд-пайплайн.
- Темпы продолжают промоутиться только после snapshot-а, даже если reconcile
  поднимает локальные сообщения.
- Новые API остаются совместимыми с существующими тестовыми двойниками.

## Контрольные материалы

- Завершённые фазы: [`docs/done/v2-phase4.md`](../done/v2-phase4.md),
  [`docs/done/v2-phase5.md`](../done/v2-phase5.md).
- История sync state: чек-лист в [`docs/inference.md`](../inference.md#совместный-план-внедрения-temp-first-синка-и-инференса),
  детали стораджа в [`docs/chat-history-sync-plan.md`](../chat-history-sync-plan.md) и схема
  в [`docs/tasks/sync-state-json.md`](sync-state-json.md).
