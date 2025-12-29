## Overflow summary & retry (Apple stateful, часть 2)

### Цель
Обработать exceededContextWindowSize в stateful Apple пути: пересчитать summary из живой session и переотправить тот же user-текст в новую session.

### Шаги
- [ ] Извлечь instructions + transcript из живой Apple `LanguageModelSession` (использовать публичный `transcript`, отпилить упавший user).
- [ ] Сформировать summary1: через оркестратор (тримминг по Apple лимиту, role-префиксы), финальный summarizer-чанк вне transcript.
- [ ] clearRuntime → создать новую conversation session с `system + summary1` → один retry того же user (overflow на первом turn → ошибка).
- [ ] Тримминг transcript перед summary (орchestrator) обязателен, минимум последний turn сохраняется.
- [ ] Тесты: overflow >1 turn успешно ретраится; overflow первого turn → ошибка; trimming не падает по лимиту; retry ровно один раз.

### Инварианты
- Одна session на conversationId, без checkpoint в сторе.
- Источник transcript/инструкций — живая Apple session; не дублировать в сторе.

