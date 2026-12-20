# Этап 2. Разрешение и частота

**Цель:** выбор режима дисплея из меню с подтверждением и автоматическим откатом.

**Предусловия:** этап 1. Фикстуры режимов: `mbd-probe modes <id> --json` для каждого из
трёх дисплеев → `Tests/DisplayCoreTests/Fixtures/modes/{builtin,lg-usbc,lg-hdmi}.json`.

## Задачи

### 2.1 Каталог режимов (`Modes/ModeCatalog.swift`, чистый код)

На входе — `[DisplayMode]`, на выходе — структура для UI:

- убрать `!isUsableForDesktop`;
- убрать дубли по `(width, height, pixelWidth, pixelHeight, refreshRate округлённая до 0,01)`;
- сгруппировать по «выглядит как» (`width × height`); внутри группы — HiDPI и обычный
  варианты, внутри варианта — список частот по убыванию;
- отметить родной (`isNative`) и рекомендуемый (`isDefault`) режимы;
- сортировка групп: по ширине по убыванию;
- флаг «только HiDPI» (по умолчанию для Retina-экранов и 4K показываем HiDPI и родное
  разрешение, остальное — под «Показать все режимы»).

Публичный API:

```swift
public struct ModeCatalog: Sendable {
    public init(modes: [DisplayMode], current: DisplayMode?)
    public var groups: [ResolutionGroup]          // для меню
    public func refreshRates(for resolution: ResolutionKey) -> [Double]
    public func bestMatch(for spec: ModeSpec) -> DisplayMode?   // для профилей (этап 5)
}
```

### 2.2 Применение (`Modes/ModeController.swift`)

```swift
@MainActor
public final class ModeController {
    public init(system: DisplaySystem)
    public func apply(_ mode: DisplayMode, to display: CGDirectDisplayID,
                      option: CGConfigureOption) throws        // без значения по умолчанию
}
```

- Ручная смена из меню: сначала `.forSession`; после «Оставить» тот же режим применяется
  повторно с `.permanently` (это `commit` у `PendingChange`). Если приложение упадёт во
  время ожидания, система не запомнит неподходящий режим.
- Профили (этап 5) применяют с `.permanently` сразу, кроме ручного применения с
  подтверждением — там та же схема.

- Найти `CGDisplayMode` заново: `CGDisplayCopyAllDisplayModes(id, options)` с теми же
  опциями, что при чтении, и совпадением по `ioModeID`, затем по размерам и частоте.
- `CGBeginDisplayConfiguration` → `CGConfigureDisplayWithDisplayMode(config, id, mode, nil)` →
  `CGCompleteDisplayConfiguration(config, option)`; при ошибке — `CGCancelDisplayConfiguration`.
- Ошибки — типизированные (`ModeError.modeNotFound`, `.configurationFailed(CGError)`).

### 2.3 Подтверждение с откатом (`App/Sources/HUD/ConfirmChangePanel.swift`)

- После смены режима из меню показать на **изменённом** дисплее панель: «Оставить этот
  режим? Откат через 15 с», кнопки «Оставить» (Return) и «Вернуть» (Esc).
- `NSPanel`, `.nonactivatingPanel`, уровень `.modalPanel`, по центру экрана, на всех
  рабочих столах (`collectionBehavior: [.canJoinAllSpaces, .fullScreenAuxiliary]`).
- Таймер истёк или «Вернуть» → применить предыдущий режим. Логика таймера и состояния —
  в DisplayCore (`PendingChange`, `core-api.md`), панель только отображает.
- `PendingChange` и панель делаются **общими**: текст и действия `commit`/`revert`
  передаются снаружи. Этап 3 использует их для выключения экрана, этап 5 — для ручного
  применения профиля, этап 7 — для раскладки из настроек.
- Если за время ожидания дисплей отключился — отменить ожидание без отката.
- Автоприменение профилей и правила (этап 5) подтверждения не требуют.

### 2.5 Базовая геометрия (`Arrangement/ArrangementMath.swift`, чистый код)

`normalize` (сдвинуть координаты так, чтобы главный был в (0, 0)) и `makeMain` (назначить
главным другой дисплей, пересчитав все координаты). Нужны этапу 3 (смена главного перед
выключением) и этапу 5. `layout`, `snap`, `resolveOverlaps` добавляются на этапах 5 и 7.
Сигнатуры — в `core-api.md`.

### 2.4 Меню

Внутри секции дисплея:

- «Разрешение»: список групп из `ModeCatalog` (HiDPI по умолчанию), отметка текущей,
  значок «родное»; пункт «Показать все режимы» раскрывает полный список.
- «Частота»: частоты для текущего разрешения, если их больше одной.
- Для встроенного экрана с ProMotion показывать частоту как в системе («ProMotion», 120,
  60, 50, 48, 47,95) — фактические значения из режимов.

## Тесты

- `ModeCatalogTests` на трёх фикстурах: количество групп, отсутствие дублей, текущий режим
  найден, родной отмечен, HiDPI 1920 × 1080 на 4K присутствует.
- `bestMatch`: точное совпадение, частота 59,94 против 60, отсутствующий режим → `nil`.
- `PendingChangeTests`: подтверждение, отказ, истечение таймера, отключение дисплея; новое
  изменение при активном ожидании подтверждает предыдущее.
- `ModeControllerTests` с `FakeDisplaySystem`: ручная смена идёт с `.forSession`, `commit` —
  с `.permanently`.
- `ArrangementMathTests`: `normalize`, `makeMain` для горизонтальной и вертикальной раскладки.

## Критерии приёмки

- [ ] Список режимов в меню совпадает по набору с системными настройками
      (Системные настройки → Дисплеи → «Показать все разрешения»).
- [ ] **[пользователь]** Смена разрешения LG на 2560 × 1440 HiDPI и обратно работает,
      панель появляется на нужном мониторе.
- [ ] **[пользователь]** Без подтверждения режим откатывается через 15 с.
- [ ] После «Оставить» режим сохраняется после переподключения монитора (`.permanently`);
      без подтверждения — нет.

## Подводные камни

- Режим, полученный без `kCGDisplayShowDuplicateLowResolutionModes`, не найдётся в списке
  с этой опцией и наоборот: опции везде одинаковые.
- После смены режима меняются `bounds` и могут поехать соседние дисплеи: macOS
  перекладывает раскладку сам. Не пытаться исправлять на этом этапе (это этап 5).
- `refreshRate == 0` бывает у встроенных панелей: показывать «—» и не группировать по нему.
