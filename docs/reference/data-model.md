# Модель данных

Типы живут в `Packages/DisplayCore/Sources/DisplayCore/`. Все — `struct` или `enum`,
`Sendable`, `Codable`, `Hashable`, если не сказано иное.

## Идентичность дисплея

`CGDirectDisplayID` не годится для хранения: он меняется после переподключения и между
загрузками. Для профилей и настроек используем `DisplayIdentity`.

```swift
public struct DisplayIdentity: Codable, Hashable, Sendable {
    public var vendorID: UInt32            // CGDisplayVendorNumber
    public var productID: UInt32           // CGDisplayModelNumber
    public var serialNumber: UInt32?       // CGDisplaySerialNumber, nil если 0
    public var alphanumericSerial: String? // IORegistry ProductAttributes.AlphanumericSerialNumber
    public var uuid: String?               // CGDisplayCreateUUIDFromDisplayID (ColorSync)
    public var isBuiltin: Bool
    public var productName: String         // NSScreen.localizedName / ProductAttributes.ProductName
    public var manufactureYear: Int?
    public var manufactureWeek: Int?
    public var portHint: String?           // путь фреймбуфера (dispext0…), только как последний критерий
}
```

**Равенство и ключ.** Синтезированные `Equatable`/`Hashable` не годятся: `productName`
зависит от источника (NSScreen или IORegistry) и языка, `portHint` меняется при смене порта,
`uuid` и дата выпуска — подсказки. `==` и `hash(into:)` реализуются вручную по стабильным
полям: `isBuiltin`, `vendorID`, `productID`, `serialNumber`, `alphanumericSerial`.

Строковый ключ для словарей в `UserDefaults` (алиасы, переопределения, хоткеи входов):

```swift
extension DisplayIdentity {
    /// "builtin" для встроенного, иначе "<vendor>:<product>:<serial|alnum|->".
    public var key: String
}
```

Везде, где в плане написано `identityKey`, имеется в виду `DisplayIdentity.key`. Для двух
одинаковых мониторов без серийных номеров ключи совпадут — это известное ограничение:
такие мониторы различает только `DisplayMatcher` (по порту), а настройки по ключу у них общие.

### Сопоставление (`DisplayMatcher`)

Сравнение сохранённой `DisplayIdentity` с текущими дисплеями даёт счёт:

| Критерий | Счёт |
|---|---|
| Оба встроенные | совпадение сразу, другие критерии не нужны |
| `uuid` совпал | 100 |
| `vendorID` и `productID` совпали | обязательное условие для всех строк ниже, иначе 0 |
| `serialNumber` совпал (оба не nil) | +50 |
| `alphanumericSerial` совпал | +50 |
| `serialNumber` или `alphanumericSerial` есть у обоих и **различаются** | 0 (точно другой монитор) |
| год и неделя выпуска совпали | +5 |
| `portHint` совпал | +3 |

Порог совпадения: 1 и выше при соблюдении обязательного условия. Назначение
профиль → дисплеи делается как задача о назначениях: перебираем перестановки (дисплеев
мало, ≤ 6) и выбираем назначение с максимальной суммой; при равенстве лучших вариантов
профиль считается неоднозначным и автоматически не применяется (вручную — с предупреждением).

Тесты: два одинаковых монитора с разными серийниками, с одинаковыми без серийников (решает
порт), монитор поменял порт, встроенный, сравнение LG 30470 и 30471.

### Подпись набора дисплеев

`DisplaySetSignature` — отсортированный список `DisplayIdentity.key` **подключённых**
дисплеев. Правила состава:

- встроенный входит всегда, независимо от крышки (состояние крышки — отдельное поле снимка
  и отдельные события);
- дисплеи, отключённые нами (`PowerState != .on`), входят: физически они подключены;
- зеркалируемые дисплеи входят.

Поэтому ручное выключение встроенного экрана или смена зеркалирования **не меняют**
подпись и не запускают автоприменение. Подпись меняется только от физического подключения
и отключения мониторов.

Используется в логах, для быстрого поиска профиля и в условиях правил. Окончательное
решение «подходит ли профиль» принимает `DisplayMatcher`, а не сравнение строк.

## Снимок состояния

```swift
public struct SystemSnapshot: Sendable, Equatable {
    public var displays: [DisplayState]
    public var lidClosed: Bool
    public var powerSource: PowerSource        // .ac, .battery, .ups
    public var capturedAt: Date
}

public struct DisplayState: Sendable, Equatable, Identifiable {
    public var id: CGDirectDisplayID
    public var identity: DisplayIdentity
    public var isOnline: Bool
    public var isActive: Bool
    public var powerState: PowerState          // .on, .offSkyLight, .offMirrorDim (core-api.md)
    public var isMain: Bool
    public var mirrorOf: CGDirectDisplayID?    // CGDisplayMirrorsDisplay
    public var bounds: CGRect                  // CGDisplayBounds, глобальные координаты в точках (не сохраняется)
    public var rotation: Double
    public var currentMode: DisplayMode?
    public var availableModes: [DisplayMode]
    public var capabilities: DisplayCapabilities // ddc, brightnessMethod, volume…
}

public struct DisplayMode: Codable, Hashable, Sendable {
    public var ioModeID: Int32                 // CGDisplayModeGetIODisplayModeID, только внутри сессии
    public var width: Int                      // точки
    public var height: Int
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var refreshRate: Double
    public var isUsableForDesktop: Bool
    public var isNative: Bool                  // kDisplayModeNativeFlag
    public var isDefault: Bool                 // kDisplayModeDefaultFlag
    public var isHiDPI: Bool { pixelWidth > width }
}
```

Для хранения в профиле используется `ModeSpec` без `ioModeID` (он может отличаться между
подключениями): `width`, `height`, `pixelWidth`, `pixelHeight`, `refreshRate`. Поиск режима по
`ModeSpec`: точное совпадение размеров, частота с допуском ±0,5 Гц, при нескольких —
ближайшая частота.

## Профиль

```swift
public struct Profile: Codable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var autoApply: Bool                 // применять автоматически, когда набор дисплеев подходит
    public var displays: [DisplayConfig]
    public var createdAt: Date
    public var updatedAt: Date
}

public struct DisplayConfig: Codable, Sendable {
    public var identity: DisplayIdentity
    public var enabled: Bool?                  // false — отключить; nil — не менять
    public var isMain: Bool?                   // true — сделать главным; nil/false — не менять
    public var origin: Point?                  // относительно главного (главный = 0,0), точки
    public var mode: ModeSpec?
    public var mirrorOf: MirrorSetting?        // nil — не менять
    public var brightness: Double?             // 0…1, nil — не менять
    public var contrast: Double?
    public var volume: Double?
}

public enum MirrorSetting: Codable, Sendable {
    case none                                  // снять зеркалирование
    case of(DisplayIdentity)                   // зеркалировать указанный
}
```

### Семантика частичных профилей

- Любое поле со значением `nil` означает «не менять». Так выражаются частичные профили,
  например «только яркость на ночь».
- Дисплеи, которых нет в профиле, профиль не трогает.
- Дисплей из профиля, который сейчас не подключён, пропускается (с записью в
  `ApplyReport`).
- `origin` учитывается, только если у профиля есть главный дисплей (`isMain == true`)
  и он подключён; иначе координаты пропускаются.
- Профиль, сохранённый через «Сохранить текущее как профиль», полный: все поля заполнены
  для всех подключённых дисплеев.
- **Автоприменение** (`autoApply`) требует `MatchResult.exact`: все дисплеи профиля найдены
  и лишних подключённых внешних нет. **Ручное применение и правила** допускают
  `.partial`: применяется к найденным дисплеям.
- Валидация при сохранении: не больше одного `isMain == true`; дисплей не может быть
  одновременно `enabled == false` и `mirrorOf == .of(…)`. Требование «хотя бы один
  включённый» проверяется не при сохранении, а `PowerGuard` на итоговом состоянии во время
  применения.

## Правила (триггеры)

```swift
public struct TriggerRule: Codable, Identifiable, Sendable {
    public var id: UUID
    public var isEnabled: Bool
    public var event: TriggerEvent
    public var condition: TriggerCondition?    // опционально: только при таком наборе дисплеев
    public var profileID: UUID
}

public enum TriggerEvent: String, Codable, Sendable {
    case displaySetChanged, lidOpened, lidClosed, powerAC, powerBattery, wake, appLaunch
}

public enum TriggerCondition: Codable, Sendable {
    case displaysPresent([DisplayIdentity])    // все перечисленные подключены
    case displaysAbsent([DisplayIdentity])     // ни одного из перечисленных нет
}
```

`TriggerCondition` и `MirrorSetting` кодируются вручную в явную форму, а не синтезированным
`Codable` для перечислений с ассоциированными значениями:

```json
{ "kind": "displaysPresent", "displays": [ { "vendorID": 7789, "productID": 30470, … } ] }
{ "kind": "none" }
{ "kind": "of", "display": { "vendorID": 7789, "productID": 30471, … } }
```

Автоприменение профилей с `autoApply = true` — это встроенное правило
`displaySetChanged → лучший подходящий профиль`, его не нужно создавать вручную.
Явные правила приоритетнее.

## Хранение

- Файл: `~/Library/Application Support/MacBetterDisplay/profiles.json`.
- Корневой объект:

```json
{
  "schemaVersion": 1,
  "profiles": [
    {
      "id": "6E0F7A52-1F43-4F7B-9C1D-2A0E5B1C9D11",
      "name": "Стол: два LG, встроенный выключен",
      "autoApply": true,
      "createdAt": "2026-12-20T18:00:00Z",
      "updatedAt": "2026-12-20T18:00:00Z",
      "displays": [
        {
          "identity": { "vendorID": 7789, "productID": 30470, "serialNumber": 123456,
                        "isBuiltin": false, "productName": "LG HDR 4K" },
          "enabled": true,
          "isMain": true,
          "origin": { "x": 0, "y": 0 },
          "mode": { "width": 1920, "height": 1080, "pixelWidth": 3840, "pixelHeight": 2160, "refreshRate": 60 },
          "brightness": 0.7
        },
        {
          "identity": { "vendorID": 7789, "productID": 30471, "serialNumber": 654321,
                        "isBuiltin": false, "productName": "LG HDR 4K" },
          "enabled": true,
          "isMain": false,
          "origin": { "x": 1920, "y": 0 },
          "mode": { "width": 1920, "height": 1080, "pixelWidth": 3840, "pixelHeight": 2160, "refreshRate": 60 },
          "brightness": 0.7
        },
        {
          "identity": { "vendorID": 1552, "productID": 41055, "isBuiltin": true, "productName": "Color LCD" },
          "enabled": false,
          "isMain": false
        }
      ]
    }
  ],
  "rules": [
    { "id": "0B6B3C1E-6A0A-4B57-8D8B-61F2C0B7E4A2", "isEnabled": true,
      "event": "lidOpened", "profileID": "6E0F7A52-1F43-4F7B-9C1D-2A0E5B1C9D11" }
  ]
}
```

- Кодировщик: `JSONEncoder` с `dateEncodingStrategy = .iso8601`,
  `outputFormatting = [.prettyPrinted, .sortedKeys]`; декодер с `.iso8601`. Поля `nil`
  не записываются (синтезированный `encodeIfPresent`).
- Запись атомарная (`Data.write(to:options: .atomic)`), с резервной копией
  `profiles.json.bak` перед перезаписью.
- `schemaVersion` начинается с 1. Функция миграции `migrate(from:json:)` с пустым
  набором миграций; механизм проверяется тестом на синтетической «версии 0» в фикстурах
  (тот же формат без `schemaVersion`). При неизвестной будущей версии — не перезаписывать
  файл, работать только на чтение и показать предупреждение.
- Серийные номера в файле — это нормально: файл локальный и не коммитится. В примерах и
  фикстурах тестов использовать вымышленные номера.

## Прочие настройки

`UserDefaults` через обёртку `AppSettings` в DisplayCore (не `Settings`: это имя занято
сценой SwiftUI) и `@AppStorage` в UI с теми же ключами. Ключи — константы в
`AppSettings.Key`, чтобы не расходились.

| Ключ | Тип | По умолчанию | Этап |
|---|---|---|---|
| `brightnessStep` | Double | 1/16 | 4, 6 |
| `hotkeyTarget` | `allDisplays` / `displayUnderCursor` | `displayUnderCursor` | 6 |
| `syncBrightnessWithBuiltin` | Bool | false | 4 |
| `brightnessSyncOffsets` | `[DisplayIdentity.key: Double]` | [:] — смещение внешнего относительно встроенного | 4 |
| `brightnessMethodOverride` | `[DisplayIdentity.key: BrightnessMethod]` | [:] | 4 |
| `interceptMediaKeys` | Bool | false (требует Accessibility) | 6 |
| `audioDeviceDisplayMap` | `[audioDeviceUID: DisplayIdentity.key]` | [:] — какой монитор у аудиоустройства | 6 |
| `confirmTimeoutSeconds` | Int | 15 | 2 |
| `powerMethod` | `auto` / `skyLight` / `mirrorDim` | `auto` (по итогам этапа 1) | 3 |
| `keepBuiltinOffAfterWake` | Bool | true | 3 |
| `reenableOnQuit` | Bool | true | 3 |
| `disabledDisplays` | `[DisabledDisplayRecord]` | [] — для восстановления после перезапуска | 3 |
| `autoApplyEnabled` | Bool | true — глобальная пауза автоприменения и правил | 5 |
| `autoApplyDelaySeconds` | Double | 1.5 | 5 |
| `displayAliases` | `[DisplayIdentity.key: String]` | [:] — пользовательские имена | 7 |
| `inputSources` | `[DisplayIdentity.key: InputConfig]` | [:] | 9 |

```swift
public struct DisabledDisplayRecord: Codable, Sendable {
    public var identity: DisplayIdentity
    public var lastDisplayID: CGDirectDisplayID
    public var method: PowerState                   // .offSkyLight или .offMirrorDim
    public var savedBrightness: Double?             // для .offMirrorDim
    public var savedMirrorSource: DisplayIdentity?  // зеркало, которое было до выключения (восстановить при включении)
    public var savedWasMain: Bool
    public var disabledAt: Date
}
```
