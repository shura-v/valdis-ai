# Unfinished LocalMessageFacet streaming

- Сейчас при рестарте state `.streaming` → `.error("Unfinished response")` и автоматически перезапускает **server-backed** inference (resume шлёт заново `conversation.items.create`). Нужно починить, чтобы локальные стримы отмечались как незавершённые, но при этом не перезапускался серверный поток.
- Цель: autoresume должен работать через `conversation.response.create` без повторной отправки текста, локальные `.streaming` после краша переходят в `.error("Unfinished response")` и ждут user input.
