# Audio interruption recovery

Статус: активная задача.

## Scope and intent

- Вернуть resume-after-interruption semantics для chat audio на iOS без возврата app lifecycle в роль общего драйвера audio state machine.
- Сохранить текущий контракт: background/inactive сами по себе не должны запускать generic stop/restart logic.
- Добавить только узкий recovery path для случая, когда активный диктант был временно сорван системным interruption и должен восстановиться после возвращения приложения в active state.

## Invariants

- `ChatAudioRuntime` остаётся owner chat-audio lifecycle; reducer не принимает решений о recovery.
- App lifecycle не должен снова стать общим источником `start/stop/restart` для audio flow.
- Recovery path должен срабатывать только для interruption-сценария, а не для любого `didBecomeActive`.
- Explicit user stop всегда сильнее interruption recovery.
- Recovery intent не должен переиспользовать `restartRequested`; это отдельный внутренний смысл.

## Plan

### Phase 1 — Runtime contract

- [ ] Добавить в `ChatAudioRuntime.EngineState` внутренний interruption-recovery intent.
- [ ] Добавить внутренний app-activity context (`isAppActive`) только как вспомогательный факт для recovery, а не как driver обычного audio lifecycle.
- [ ] Зафиксировать правило: interruption recovery возможен только если до interruption runtime уже был в `.starting` или `.recording`.

### Phase 2 — iOS lifecycle observation

- [ ] Вернуть iOS-only lifecycle observation в `observeFeatureRuntime` для `UIApplication.didBecomeActiveNotification` и `UIApplication.willResignActiveNotification`.
- [ ] Не добавлять back any generic foreground restart policy; lifecycle events должны только обновлять interruption-recovery context.
- [ ] Оставить macOS path без дополнительных lifecycle-driven audio transitions.

### Phase 3 — Recovery semantics

- [ ] Если во время `isAppActive == false` live диктант/старт рвётся non-user path'ом и runtime уходит через invalidation/teardown, сохранять `interruptionResumeRequested = true`.
- [ ] На `didBecomeActive` consume this intent только если runtime сейчас idle, feature наблюдается, config снова валиден, и user не нажимал explicit stop.
- [ ] После успешного resumed start очищать interruption intent.
- [ ] Очищать interruption intent на explicit stop, `onDisappear`, terminal non-recoverable failure и на любых путях, где user intent больше не “продолжать текущий диктант”.

### Phase 4 — Interaction with existing restart logic

- [ ] Не смешивать interruption recovery с `restartRequested`; queued config restart и interruption resume должны быть двумя независимыми внутренними intents.
- [ ] Если во время interruption изменилась STT config, resumed path должен стартовать только с актуальной config и только один раз.
- [ ] Исключить race, где foreground recovery resurrects stale start/stop attempt или конкурирует с reconnect-driven restart.

### Phase 5 — Tests

- [ ] Добавить iOS-oriented runtime regression: active recording -> app inactive -> interruption teardown -> app active -> resumed recording.
- [ ] Добавить regression: explicit stop during/after interruption не приводит к foreground resume.
- [ ] Добавить regression: generic inactive/active bounce без teardown ничего не рестартит.
- [ ] Добавить regression: interruption during `.starting` восстанавливает только current config и не resurrects stale attempt.
- [ ] Добавить regression: interruption recovery не конфликтует с queued config restart и не стартует второй раз.

## Acceptance

- На iOS временное interruption-teardown больше не оставляет диктант навсегда в `idle`, если user возвращается в app и config снова валиден.
- Foreground сам по себе не становится generic audio restart trigger.
- Explicit stop по-прежнему финален и не переопределяется interruption recovery.
- Recovery path остаётся целиком внутри `ChatAudioRuntime`, без новых reducer-side lifecycle bridges.
