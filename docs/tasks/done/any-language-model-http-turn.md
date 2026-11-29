# HTTP-ход через активную LLM-сессию

Источник: [пункт 2.3 `any-language-model`](../../../openspec/changes/archive/2026-11-29-any-language-model/tasks.md). **Статус: проверено на `AnyLanguageModel 1.4.1`.**

## Проверено на fixtures

- [x] `LocalMessageFacet` передаёт ход нового HTTP-провайдера активной `LlmSession`, минуя `InferenceRunner`. Apple остаётся на прежнем маршруте; рабочая фабрика не переключена.
- [x] Valdis готовит контекст, включая proactive summary и выбранные изображения. Текущий запрос передаётся отдельно от `Transcript`; на следующем ходе история перечитывается. Проверены правка сообщения, отсутствие устаревшего ответа и однократная передача текста и изображений у своих сообщений.
- [x] Инструменты объявляются через `Tool` и `GenerationSchema`. SDK ведёт раунды; Valdis использует существующих исполнителей, клиентский маршрут и правила пропуска, таймаута и статуса. Локальный тест Completions проверил два результата и один сохранённый финал. Схемы оцениваются по смыслу ограничений; для открытых MCP-схем действует [зафиксированное решение](../../../openspec/changes/archive/2026-11-29-any-language-model/design.md#5-что-доказать-до-переключения).

[Проверки и разбор запросов](../../../openspec/changes/archive/2026-11-29-any-language-model/design.md) · [Прогон Xcode: 109/109](file:///tmp/valdis-alm-23-final.Bdhn08/Facet.xcresult).

## Проверено на `AnyLanguageModel 1.4.1`

- [x] Прогнан в Xcode на закреплённой неизменённой `AnyLanguageModel 1.4.1` (`ad3c5a1d1e9a36e4c55d80b9244650b60ab03c17`, фикс [upstream #431](https://github.com/huggingface/AnyLanguageModel/issues/431) в [PR #433](https://github.com/huggingface/AnyLanguageModel/pull/433)) тест `testAnthropicSendsInstructionsInTopLevelSystemWithoutDuplicatingUserMessage` в [HttpLlmCapabilityTests.swift](../../../ValdisTests/v2/HttpLlmCapabilityTests.swift): инструкция приложения передаётся в верхнеуровневом `system` и не дублируется сообщением `user`. Патч зависимости и подстановка `system` в HTTP body не используются.

Сквозной вызов инструмента клиента через WebSocket и поздний результат при замене A → B остаются в **2.4** основного плана. Перенос пункта в эту задачу не разрешает переключение рабочей фабрики.
