# Этап 1. Инвентарь дисплеев и разведка API

**Цель:** надёжный снимок состояния всех дисплеев со стабильной идентичностью и обновлением
по событиям; меню только для чтения. Параллельно — отладочная утилита `mbd-probe`, которая
на реальном железе подтверждает DDC, SkyLight и DisplayServices. Результаты разведки
определяют реализацию этапов 3 и 4.

**Предусловия:** этап 0.

## Задачи

### 1.1 Идентичность (`Inventory/DisplayIdentity.swift`, `Inventory/IORegistryReader.swift`)

- `DisplayIdentity` по `data-model.md`.
- `IORegistryReader`:
  - `framebufferInfo(for location: String) -> FramebufferInfo?` — по пути из
    `IODisplayLocation` читает `DisplayAttributes.ProductAttributes`
    (`AlphanumericSerialNumber`, `ProductName`, `YearOfManufacture`, `WeekOfManufacture`)
    и `EDID UUID`;
  - работа через `IORegistryEntryFromPath`, `IORegistryEntryCreateCFProperty`,
    обязательный `IOObjectRelease`.
- `CoreDisplayInfo` (через `CoreDisplay_DisplayCreateInfoDictionary`) отдаёт
  `IODisplayLocation`, `kCGDisplayUUID`, `kDisplayTransportType`. Если символа нет —
  идентичность строится только из CoreGraphics (`uuid` из ColorSync,
  vendor/product/serial), `portHint` пустой.
- Имя: DisplayCore кладёт в `productName` значение `ProductName` из IORegistry (или пустую
  строку). Отображаемое имя собирает приложение: алиас пользователя → `NSScreen.localizedName`
  → `productName` → локализованное «Built-in Display» / «Display vendor:product». DisplayCore
  не формирует пользовательских строк и не зависит от AppKit.
- `EDIDUUID.swift`: разбор строки `EDID UUID` (vendor, product, неделя, год). Тесты на
  двух реальных значениях, которые сохраняются в фикстуры в задаче 1.6 (пункт 9).

### 1.2 Перечень (`Inventory/DisplayInventory.swift`)

```swift
@MainActor
public final class DisplayInventory {
    public private(set) var snapshot: SystemSnapshot
    public let hub: SnapshotHub            // раздача изменений с приоритетами (core-api.md)
    public init(system: DisplaySystem, resolver: SymbolResolver = DlsymResolver())
    public func refresh()
    public func start()    // регистрирует CGDisplayRegisterReconfigurationCallback
    public func stop()
}
```

- Чтение системы — через протокол `DisplaySystem` (боевой `CGDisplaySystem`), чтобы
  инвентарь тестировался с подделкой.
- Источник ID: `CGGetOnlineDisplayList` (включает зеркалируемые). Плюс ID, отключённые нами
  (передаёт `DisabledDisplaysStore` на этапе 3), с `powerState = .offSkyLight`;
  на этом этапе у всех `powerState = .on`.
- Для каждого: `CGDisplayIsActive`, `CGDisplayIsMain`, `CGDisplayIsBuiltin`,
  `CGDisplayMirrorsDisplay`, `CGDisplayBounds`, `CGDisplayRotation`,
  `CGDisplayCopyDisplayMode`, список режимов (заготовка `ModeCatalog` из этапа 2:
  пока просто список `DisplayMode`).
- Режимы всегда запрашивать с `[kCGDisplayShowDuplicateLowResolutionModes: true]`, иначе
  HiDPI-варианты не видны.
- `lidClosed`: `IORegistryEntryCreateCFProperty` у `IOPMrootDomain`, ключ
  `AppleClamshellState`.
- Обратный вызов перенастройки: игнорировать вызовы с `.beginConfigurationFlag`; остальные
  сливать с задержкой 300 мс (события приходят пачками, по два на дисплей) и вызывать
  `refresh()` один раз. Вызов C-функции без захвата контекста, указатель на объект через
  `Unmanaged` (как в стартовом `DisplayStore`).
- Логировать каждое изменение набора дисплеев (`DisplaySetSignature`) и главного экрана.

### 1.3 Меню только для чтения (`App/Sources/MenuBar/`)

- Секция на каждый дисплей: имя (или алиас), значки «главный», «встроенный»,
  «зеркалирует X», «отключён»; текущий режим «1920 × 1080 HiDPI · 60 Гц»;
  разрешение в пикселях.
- Раскрывающийся список всех режимов (только просмотр), текущий отмечен.
- Внизу: «Обновить», «Скопировать диагностику» (JSON снимка в буфер обмена, без серийников),
  «Настройки…», «Выйти».
- `ScrollView` с `maxHeight` ≈ 600 pt: у 4K-мониторов десятки режимов.

### 1.4 Базовые обёртки системных API (в DisplayCore)

`mbd-probe` должен использовать тот же код, что и приложение, поэтому минимальные версии
создаются здесь, а этапы 2–4 их расширяют:

| Файл | Что делает на этом этапе | Кто расширяет |
|---|---|---|
| `Inventory/CGDisplaySystem.swift`, `Arrangement/CGConfigurationTransaction.swift` | `DisplaySystem` и транзакция (`core-api.md`): чтение состояния, `setMode`, `setEnabled` через SkyLight, `commit`, `cancel` | этапы 2, 3, 5 |
| `DDC/DDCPacket.swift` + `DDCPacketTests` | Пакеты и разбор ответа (`ddc.md`) | этап 4 (тесты на фикстурах), этап 9 (адрес `0x50`) |
| `DDC/DDCTransport.swift`, `DDC/IOAVServiceTransport.swift` | Протокол и боевая реализация | этап 4 |
| `DDC/DDCServiceLocator.swift` | Поиск `DCPAVServiceProxy` и сопоставление по `IODisplayLocation` | этап 4 (запасной путь по EDID UUID) |
| `Brightness/DisplayServicesBrightness.swift` | Get/Set/CanChange для встроенного | этапы 3 (запасной путь выключения), 4 |

`DDCChannel` с очередью и слиянием записей — на этапе 4; `mbd-probe` вызывает транспорт
напрямую с фиксированными паузами.

### 1.5 Утилита `mbd-probe` (`Sources/mbd-probe/`)

Разбор аргументов вручную (без зависимостей). Команды:

| Команда | Что делает |
|---|---|
| `displays` | Таблица: ID, имя, vendor:product, встроенный, главный, зеркало, bounds, текущий режим, `IODisplayLocation`, наличие DDC-сервиса |
| `modes <id> [--json]` | Все режимы дисплея; с `--json` — для фикстур тестов этапа 2 |
| `ddc services` | Все `DCPAVServiceProxy`: Location, путь, сопоставленный дисплей |
| `ddc get <id> <vcp>` | Прочитать VCP (hex или десятичное), вывести current/max и сырые байты ответа |
| `ddc set <id> <vcp> <value>` | Записать VCP |
| `power off <id> --revert-after <сек>` | Отключить дисплей через SkyLight (`.forSession`), подождать, включить обратно. Без `--revert-after` не запускается |
| `power on <id>` | Включить дисплей |
| `brightness get/set <id> [0…1]` | DisplayServices для встроенного |
| `events` | Печатать события перенастройки, крышки, питания, сна/пробуждения до Ctrl-C |
| `keys` | Печатать `NX_SYSDEFINED` события медиаклавиш (нужен Accessibility для терминала) |

`power off` перед запуском печатает предупреждение и что делать, если экран не вернулся:
открыть и закрыть крышку, переподключить кабель, выйти из системы (`.forSession` сбрасывается).
Пока экран отключён, `mbd-probe` перехватывает `SIGINT` и `SIGTERM`
(`DispatchSource.makeSignalSource`, `signal(SIGINT, SIG_IGN)`) и включает экран перед выходом,
так что Ctrl-C тоже возвращает экран.

### 1.6 Разведка на железе (вместе с пользователем)

Каждый пункт выполняется пользователем или агентом с согласия пользователя; результат
записывается в чек-лист `docs/reference/hardware.md`. Пункты 4–6 гасят экран: перед
каждым предупредить пользователя.

1. `mbd-probe displays`: какой Product ID на USB-C, какой на HDMI; сопоставились ли оба
   DDC-сервиса с дисплеями по `IODisplayLocation`.
2. `ddc get` яркости (0x10) на обоих LG; `ddc set` яркости на 30 и обратно. Подобрать
   паузу перед чтением (начать с 50 мс, уменьшать). Сохранить сырые ответы как фикстуры
   `Tests/DisplayCoreTests/Fixtures/ddc/*.hex` (это не персональные данные).
3. `ddc get` для 0x12, 0x62, 0x8D, 0x60, 0xD6: что поддерживается.
4. `power off <встроенный> --revert-after 10` в трёх состояниях: встроенный отдельным
   экраном; встроенный в зеркалировании (текущее состояние пользователя); после этого
   проверить, что окна вернулись и раскладка не сломалась.
5. Отключить встроенный (`--revert-after 60`), за это время усыпить и разбудить Mac:
   остался ли экран отключённым после пробуждения.
6. Отключить встроенный (`--revert-after 30`) и за это время выдернуть оба внешних кабеля:
   включает ли macOS встроенный сам, без нашего сторожа. Это определяет, насколько опасно
   завершение приложения с отключённым экраном (правило 7 в `PLAN.md`). Предупредить
   пользователя: до 30 с без изображения, потом `mbd-probe` вернёт экран.
7. `brightness get/set` встроенного.
8. `keys`: какие события дают клавиши яркости и громкости на встроенной клавиатуре.
   **Отложено (2026-12-22, решение пользователя):** на macOS 26+ список Accessibility
   без кнопки «+» — приложение попадает туда только само через системный запрос, а процесс
   под `opencode-pty` в списке не отображается. Нужен запуск из обычного окна терминала
   с выданным Accessibility; сделать перед этапом 6 (медиаклавиши). `mbd-probe keys`
   уже вызывает `AXIsProcessTrustedWithOptions(prompt: true)` и корректно ждёт.
9. Сохранить полные строки `EDID UUID` обоих LG в
   `Tests/DisplayCoreTests/Fixtures/edid-uuid.txt` (это не серийные номера, но проверить,
   что в строке нет серийника; если есть — заменить эти байты вымышленными).

**Решения по итогам (записать в `PLAN.md`, таблица решений):**

- DDC на HDMI работает → этап 4 как в плане; не работает → для этого монитора гамма.
- SkyLight работает и возвращает экран → этап 3 по основному пути; иначе запасной путь
  (зеркалирование + яркость 0) становится основным.

## Тесты

- `EDIDUUIDTests`: разбор реальных строк, мусорные строки → `nil`.
- `DisplayIdentityTests`: построение из подделки `DisplaySystem` и словаря IORegistry.
- `ReconfigurationDebouncerTests`: пачка событий → один `refresh` (часы подменяются).
- `SnapshotDiffTests`: изменение набора дисплеев и главного экрана распознаётся; смена
  зеркалирования не меняет `DisplaySetSignature`.
- `SnapshotHubTests`: подписчики вызываются по приоритету; отписка по токену.
- `DDCPacketTests`: контрольные суммы известных пакетов, разбор синтетического ответа
  (реальные ответы добавляются после разведки).

## Критерии приёмки

- [x] Снимок содержит все три дисплея с корректными флагами в текущей конфигурации
      пользователя (главный LG + встроенный в зеркале + второй LG) — проверено
      `mbd-probe displays` 2026-12-22.
- [x] Подключение и отключение монитора обновляет меню за ≤ 1 с, без двойных обновлений
      в логе — проверено 2026-12-22: один `refresh()` на выдёргивание и на возврат,
      в unified-логе по одной строке `Display set changed` на событие.
- [x] `DisplayIdentity` одного и того же монитора совпадает до и после переподключения
      (проверено через `mbd-probe displays`: LG HDMI — один identity до и после).
- [x] Чек-лист разведки в `hardware.md` заполнен (пп. 4–6 и 8 перенесены в
      «Отложенные задачи» `PLAN.md`), решения записаны в `PLAN.md`.
- [x] **[пользователь]** Меню показывает правильные имена и режимы — подтверждено
      скриншотом 2026-12-22.

## Известные проблемы

- `mbd-probe events` вживую не подтверждён: при реальном выдёргивании кабеля (2026-12-22)
  слушатель не напечатал ни одного события, хотя приложение в это же время обновлялось —
  то есть `CGDisplayRegisterReconfigurationCallback` в CLI-процессе под `script`/из
  не-GUI-сессии не срабатывает (добавление `NSApplication.shared` не помогло). Разобраться
  на этапе 2, когда `events` понадобится для сна/пробуждения.

## Подводные камни

- `CGDisplayBounds` для зеркалируемого дисплея совпадает с bounds источника.
- У зеркалируемого дисплея нет `NSScreen`: имя берётся из IORegistry.
- `CGDisplayModelNumber` и `CGDisplaySerialNumber` для встроенного дают значения Apple;
  `isBuiltin` надёжнее.
- Не держать `CGDisplayMode` в модели: это CF-объект, не `Sendable`. Только значения.
