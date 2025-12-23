# RealityKit

## Конвенции нейминга (RCP)

- Для каждого аватара создаём папку в Project Browser:  
    `f-asian-dress`, `m-casual-glasses`, …
- Внутри папки:
    - `main.usdc`—основная модель (shape keys + материалы, **без анимаций**)
    - `idle.usdc`, `standingIdle.usdc`, `happyIdle.usdc`, …—анимации (**без shape keys**, **без материалов**)
    - текстуры появляются **автоматом** при импорте `main.usdc`

**Почему анимации без shape keys:**  
если анимации экспортировать с shape keys, RealityKit будет затирать значения blend shapes для губ (visemes / mouthOpen и т.п.).

---

## A) RPM → GLB

1. Создать аватар на [https://valdis.readyplayer.me/avatar](https://valdis.readyplayer.me/avatar)
2. Скачать **`.glb`**

---

## B) Blender (подготовка для Mixamo)

3. Импортировать `.glb` в Blender
4. Экспорт:
    - Экспортировать в **FBX**: `File → Export → FBX`
    - Распаковать текстуры: `File → External Data → Unpack Resources`
5. Создать архив (`.zip`): **fbx + текстуры**

---

## C) Mixamo (получить анимации)

6. Залить архив в Mixamo
7. Выбрать анимации и скачать **каждую отдельно**:
    - формат **FBX**
    - **With Skin**

---

## D) Blender (сборка всех клипов в одной арматуре + экспорт USDC)

8. Открыть новый проект в Blender, импортировать `idle.fbx`
9. Открыть NLA и создать NLA-трек из keyframes idle
10. Для каждой следующей анимации:

- импортировать FBX
- создать NLA-трек **на арматуре idle**
- удалить арматуру/свет/камеру из импортнутой сцены анимации  
    Итог: одна арматура + много NLA-треков

11. Сохранить как `after_mixamo.blend`
12. Экспорт в USDC:

- **`main.usdc`**: idle, **без анимаций**, **с shape keys**, **с материалами**
- **`idle.usdc`**: idle, **с анимацией**, **без shape keys**, **без материалов**
- остальные клипы: как `idle.usdc`, каждый в отдельный `.usdc`

---

## E) Reality Composer Pro (сборка `.reality`)

13. Создать проект в RCP (сцену можно удалить, если есть)
14. В Project Browser создать папку аватара (`f-asian-dress` / `m-casual-glasses`)
15. Импортировать в эту папку `main.usdc` (текстуры подтянутся автоматически)
16. Выбрать `root` → `Add Component` → `Animation Library`
17. В Animation Library нажать `+` и добавить `idle.usdc`
18. В Timelines нажать `Create Timeline`
19. DND `Animation Action` в таймлайн
20. В action выбрать `root` как prim, включить `Repeat Forever`
21. Добавить остальные анимации через `+` в Animation Library
22. На выходе получаем `.reality` ассет
