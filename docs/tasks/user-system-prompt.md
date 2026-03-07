# User global system prompt

Статус: активная задача.

## Контекст

- Нужно добавить пользовательский system prompt, который будет применяться ко всем LLM-провайдерам.
- Текущая реализация хранит `userCustomPrompt` в `LLMParams`.
- Для server-backed уже есть переключатель источника inference settings: `useMacInferenceSettingsForServerBacked`.
- Дополнительные per-provider/per-device override-слои добавлять не хотим.

## Цель

- Ввести один глобальный пользовательский system prompt.
- Переиспользовать существующий переключатель Mac inference settings как единственный source switch для server-backed сценария.
- Упростить UX: одна настройка вместо отдельных prompt'ов на каждого провайдера.

## Принятые решения

- Источник истины для пользовательского system prompt: `AppSettings`.
- Prompt глобальный: применяется для всех провайдеров.
- `useMacInferenceSettingsForServerBacked` остаётся единственным переключателем источника prompt в server-backed чате:
  - `true` -> использовать prompt из `AppSettings` на Mac host.
  - `false` -> использовать prompt из `AppSettings` на iPhone client.
- Новых оверрайдов (per-provider/per-device/per-session) не вводим.
- Поле `LLMParams.userCustomPrompt` удаляем.

## Prompt composition contract

- Порядок system instructions в orchestrator:
  - base app/system prompt,
  - mode prompt (`text`/`voice`),
  - global user system prompt,
  - runtime additions (например, voice gender instruction, summary guard) как и раньше.
- Пользовательский prompt не заменяет базовые инструкции приложения, а добавляется отдельным слоем.

## Ограничения

- UI-лимит поля global prompt: `4096` символов.
- Это жёсткий лимит на уровне поля (`maxLength = 4096`), пользователь не может ввести больше этого значения.
- Runtime-лимит для включения в контекст: `512` токенов.
- `Save` не блокируется в процессе редактирования.
- При нажатии `Save` выполняется валидация:
  - если значение превышает `512` токенов, показывается alert и сохранение не выполняется.

## UI

- Добавить отдельную секцию над блоком `LLMParams`:
  - Заголовок: `Global System Prompt`.
  - Описание: `Applies to all providers.`
- Кнопка внутри секции prompt:
  - `Save`.
- Не использовать общую кнопку `Save` под `LLMParams`, чтобы не создавать впечатление, что сохраняются все настройки экрана.
- Не переиспользовать `MultilineTextInput` целиком для этой задачи.
- Вынести текущий `baseEditor` (platform ветвление macOS/iOS) в отдельный переиспользуемый компонент `PlatformTextEditor`.
- Перевести `MultilineTextInput` на использование `PlatformTextEditor` вместо private `baseEditor`.
- Использовать `PlatformTextEditor` в секции `Global System Prompt`, где нужен только базовый multiline editor без лишней обвязки.

## Realtime/server-backed behavior

- При server-backed запросах источник prompt определяется только `useMacInferenceSettingsForServerBacked`.
- Отдельный protocol-уровень override для prompt не добавляем.
- При `useMacInferenceSettingsForServerBacked = false` prompt должен доходить до host-инференса из client source.

## Placement and WS contract

- Хранение prompt:
  - `AppSettings.globalSystemPrompt` (единый источник на устройство).
- WS поле для передачи prompt:
  - добавить `global_system_prompt: String?` в `ConversationItemsCreateEvent.ResponseEnvelope`;
  - добавить `global_system_prompt: String?` в `ConversationResponseCreateEvent`.
- Серверный приём:
  - `RealtimeRoutes+Messages` должен читать `global_system_prompt` и передавать в `LocalMessageRequest`/`InferenceRequest`.
- Для `server-backed` важно покрыть все пути:
  - обычная отправка (`conversation.items.create` + `create_response`);
  - редактирование сообщения (`ConversationItemUpdateRequestEvent.create_response`);
  - retry/resume (`conversation.response.create`).
- Правило источника для WS:
  - `useMacInferenceSettingsForServerBacked = true` -> клиент отправляет `global_system_prompt = nil` (хост использует свой `AppSettings`);
  - `useMacInferenceSettingsForServerBacked = false` -> клиент отправляет prompt из локального `AppSettings`.

## Compatibility decision

- Backward compatibility intentionally out of scope for this migration.
- Обоснование: на момент миграции `LLMParams.userCustomPrompt` пуст у активных клиентов.
- Допускается breaking cleanup по внутреннему контракту без поддержки mixed-version поведения old/new клиента и сервера.

## Минимальный инкремент (границы шага)

- [x] Добавить `globalSystemPrompt` в `AppSettings` + персист.
- [x] Подключить `globalSystemPrompt` в `PromptOrchestrator` вместо `LLMParams.userCustomPrompt`.
- [x] Удалить `userCustomPrompt` из `LLMParams` и связанных вызовов.
- [x] Обновить server-backed flow, чтобы источник prompt следовал `useMacInferenceSettingsForServerBacked`.
- [x] Добавить `global_system_prompt` в WS контракт (`create_response` и `conversation.response.create`) и прокинуть через server-backed capability/routes.
- [x] Покрыть `edit` и `retry/resume` пути передачей `global_system_prompt`.
- [x] Добавить UI-секцию `Global System Prompt` над `LLMParams` с отдельной кнопкой `Save`.
- [x] Вынести `baseEditor` в `PlatformTextEditor` и перевести `MultilineTextInput` на новый компонент.
- [x] Использовать `PlatformTextEditor` в UI секции `Global System Prompt`.
- [x] Ввести лимиты: `4096` chars (жёсткий `maxLength` поля) и `512` tokens (валидация по нажатию `Save` с alert при превышении).
- [x] Обновить/добавить тесты на prompt composition, server-backed source switch и лимиты.

## Acceptance

- Один глобальный пользовательский system prompt применяется для всех провайдеров.
- В server-backed режиме источник prompt корректно переключается текущим `useMacInferenceSettingsForServerBacked`.
- В коде не осталось `LLMParams.userCustomPrompt`.
- UI ясно отделяет сохранение глобального prompt от редактирования `LLMParams`.
- Лимиты `4096` chars и `512` tokens соблюдаются; `4096` enforced через `maxLength`, `Save` валидирует только токен-лимит и показывает alert при превышении.
- Решение о non-backward-compatible миграции явно зафиксировано в задаче.
