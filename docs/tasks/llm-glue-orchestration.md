# LLM glue orchestration extraction

## Контекст
- Сейчас LLM capability содержит общий "glue" код: cancel/pending, сбор событий, сбор итогового результата.
- Хотим отделить этот слой оркестрации, чтобы позже можно было подключить LangGraph без болей.
- ВАЖНО: в этой задаче реализуем только glue и общую оркестрацию; LangGraph НЕ подключаем и НЕ внедряем.

## Задачи
- [ ] Вынести общий glue в internal модуль/тип (например, builder/collector), который получает `LlmInferenceRequest` + `PromptEnvelope` и возвращает `AsyncStream<LlmSessionEvent>`.
- [ ] Вынести сбор результата в общий collector (например, `collectResponse(from:events) -> LlmResponseResult`).
- [ ] Обновить `OllamaLlmCapability` и `AppleFoundationLlmCapability` так, чтобы они использовали общий glue без изменения поведения.
- [ ] Не добавлять новых публичных API, кэшей или LangGraph интеграции.
- [ ] Обновить тесты только если они ломаются от рефакторинга (без расширения покрытия).
