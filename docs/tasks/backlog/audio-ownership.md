# Audio flow ownership

## Context
- Управление аудио сейчас размазано между UI/рендерерами и фичами (автоплей, стопы, idle-timer).
- Цель: единый хозяин — `ChatRootFeature`, UI только отправляет намерения, дети (Conversation/Audio/Speech) исполняют свои подсистемы.

## План
- [ ] Ввести root-интенты для управления аудио/стопом (`stopButtonTapped`, `micToggleTapped` или аналог) и маршрутизировать их в Conversation/Audio/Speech, обновляя idle-timer в Root.
- [ ] Перенести автоплей в Root: получать сигнал о завершении стриминга (streaming → idle) из Conversation и решать автоплей по политике (mic активен или interaction == .audio); убрать обработчики в UI.
- [ ] Перевести кнопки стопа/мика на root-интенты и удалить прямые вызовы Conversation/Speech из рендереров; Root решает, что останавливать.
- [ ] Привести lifecycle: Speech/Audio не останавливаются из-за исчезновения вью при смене surface; стоп только по явным root-событиям (выход/стоп-кнопка/другие политики Root).
- [ ] Acceptance: микротоггл и стоп работают на обоих surface (text/hybrid + audio), автоплей срабатывает по политике Root, idle-timer ведет себя корректно, в UI нет бизнес-логики/политик.
