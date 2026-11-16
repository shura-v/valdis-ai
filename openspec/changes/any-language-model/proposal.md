# Proposal

## Why

HTTP LLM-подключение должно определяться протоколом и адресом, а не названием сервера. Текущие брендовые adapters и обходы несовместимостей разрастаются; выбранный AnyLanguageModel должен заменить старые SDK и обеспечить расширяемые запросы к локальным и удалённым endpoints.

## What Changes

- Перевести HTTP LLM на `huggingface/AnyLanguageModel` 1.3.0: `completions`, `responses`, `anthropic`, явный Base URL, необязательный API Key, дополнительные JSON-параметры и protocol-specific reasoning/thinking. Генерация получает **полный JSON-ответ без streaming/SSE**; существующий событийный контракт приложения сохраняется.
- **BREAKING:** заменить брендовые HTTP providers одним общим HTTP LLM-подключением с API Type. Удалить native Ollama adapter и специальные пути LM Studio, OpenRouter, oMLX, Grok и остальных брендов: model listing/metadata, исправление ответов, дополнительные headers, фильтрацию и приоритеты моделей, URL presets, seeds, ограничения платформ и timeout-политику по бренду. Серверы остаются доступны через выбранный совместимый API; их native model-management функции больше не поддерживаются.
- Включить в этот change UI подключения: необязательные `Alias` и защищённый `API Key`, обязательные `API Type` и `Base URL`; список с alias и адресом, кнопками edit/delete справа, редактирование в модальном окне. Responses доступен пользователю наравне с остальными API. Получать модели только через стандартный endpoint выбранного протокола, без брендовых обходов и придуманных defaults.
- Выполнить сохраняющую миграцию: существующий Anthropic → `anthropic`, остальные HTTP LLM-подключения → `completions`. Сохранить IDs, aliases, Keychain references/секреты, выбранные подключения и модели; преобразовать адреса из прежней семантики и удалить устаревшие брендовые данные. Новая установка не создаёт брендовых подключений автоматически.
- Сохранить `PromptEnvelope` источником контекста и `InferenceRunner` владельцем tool loop. Проверить полные ответы, history/images, reasoning и продолжение инструментов до переключения рабочих путей. При ограничении SDK остановиться с воспроизводящим примером, без streaming-обхода, подмены API, тихой потери данных или runtime fallback к старому SDK.

Граница изменения — HTTP LLM целиком: домен, хранение, настройки, стандартный model listing, генерация и удаление старого кода. Apple/on-device, client/server transport и STT/TTS сохраняют поведение. Общие switches и consumers обновляются только в объёме нового HTTP kind. Специальные доработки совместимости Ollama не входят в работу.

## Capabilities

### New Capabilities

- `http-llm-generation`: настройка и сохранение HTTP LLM-подключений по API type, стандартный выбор модели, non-streaming генерация с расширяемыми параметрами, контекстом приложения и внешним исполнением инструментов.

### Modified Capabilities

Нет. Контракты `mcp-tool-execution` и `mcp-tool-sources` сохраняются: SDK не становится исполнителем MCP-инструментов.

## Impact

- `Valdis/Core/Domain/`, `Core/Persistence/`, `Core/Composition/`, `Core/Config/`: HTTP kind/API type, snapshots, сохраняющая миграция, выбор подключения и удаление брендовых defaults/bootstrap.
- `Valdis/Features/Setup/`: общий список HTTP подключений и modal editor; одинаковый API-based доступ на поддерживаемых платформах вместо брендовой фильтрации.
- `Valdis/Core/v2/Capabilities/` и HTTP prompt/response helpers: единая capability вместо старых HTTP реализаций; стандартный model listing; сохранение стыков с runner, tools, вложениями и сохранением сообщений.
- `Valdis.xcodeproj/` и SwiftPM: точная неизменённая AnyLanguageModel 1.3.0; любые патчи зависимостей запрещены. После отката эксперимента compatibility gate вновь открыт, пригодность выбранной границы публичного API требует анализа до продолжения. Удаление MacPaw/OpenAI и SwiftAnthropic — только после переноса всех потребителей. Swift 6.3 toolchain, `SWIFT_VERSION = 6.0`, прежние app deployment targets macOS 15 / iOS 18.
- `ValdisTests/`, `docs/inference.md` и затронутая документация настроек: миграционные и контрактные regression tests, удаление тестов исключённых брендовых функций. Пользователь явно разрешил предусмотренные checklist build/test gates и отдельные коммиты после выполненных пунктов; живые endpoints проверяются по отдельной просьбе.

Работа планируется по проверяемым инкрементам в ветке `experiment/any-language-model`. Обновление этих артефактов не запускает реализацию, миграцию пользовательской базы, сборку, коммит или публикацию.
