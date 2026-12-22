# Внутренние протоколы и типы DisplayCore

Справочник по типам, на которые ссылаются этапы. Модель данных (идентичность, снимок,
профиль, правила) — в `data-model.md`. Здесь — швы между компонентами. Сигнатуры —
ориентир: имена и поля можно уточнять, но смысл и владелец должны остаться.

## Правило про строки

DisplayCore не формирует строк для пользователя. Он отдаёт данные (`productName` из
IORegistry, `isBuiltin`, перечисления ошибок), а приложение превращает их в текст через
String Catalog. Это касается имён дисплеев («Built-in Display» / «Встроенный дисплей»),
имён профилей по умолчанию и текстов ошибок.

## Системные швы

```swift
/// Чтение состояния и применение конфигурации через CoreGraphics.
@MainActor
public protocol DisplaySystem: AnyObject {
    func onlineDisplayIDs() -> [CGDirectDisplayID]
    func state(of id: CGDirectDisplayID) -> RawDisplayState?        // всё из CG + CoreDisplay + IORegistry
    func modes(of id: CGDirectDisplayID) -> [DisplayMode]
    func begin() throws -> ConfigurationTransaction
}

/// Одна транзакция CGBeginDisplayConfiguration … Complete/Cancel.
@MainActor
public protocol ConfigurationTransaction: AnyObject {
    func setMode(_ mode: DisplayMode, for id: CGDirectDisplayID) throws
    func setOrigin(_ origin: Point, for id: CGDirectDisplayID) throws
    func setMirror(of id: CGDirectDisplayID, source: CGDirectDisplayID?) throws   // nil — снять
    func setEnabled(_ enabled: Bool, for id: CGDirectDisplayID) throws            // SkyLight; бросает, если недоступно
    func commit(_ option: CGConfigureOption) throws
    func cancel()
}

/// Источник системных событий (крышка, питание, сон, пробуждение, запуск).
@MainActor
public protocol EventSource: AnyObject {
    var events: AsyncStream<SystemEvent> { get }
}

public enum SystemEvent: Sendable, Equatable {
    case displaysReconfigured          // уже после слияния пачки (300 мс)
    case lidOpened, lidClosed
    case powerSourceChanged(PowerSource)
    case screensDidSleep, screensDidWake, systemDidWake
    case appLaunched
}
```

Боевые реализации: `CGDisplaySystem`, `CGConfigurationTransaction`, `IOKitEventSource`
(крышка, питание) и `WorkspaceEventSource` (сон и пробуждение; живёт в `App`, потому что
использует `NSWorkspace`, и передаётся в DisplayCore как `EventSource`). В тестах —
`FakeDisplaySystem` с изменяемым состоянием и журналом вызовов.

## Загрузка приватных символов

```swift
public protocol SymbolResolver: Sendable {
    func resolve(_ name: String, in library: PrivateLibrary) -> UnsafeMutableRawPointer?
}
public struct DlsymResolver: SymbolResolver { … }      // боевой, кэширует dlopen-хэндлы
```

Каждый сервис с приватными API получает `SymbolResolver` в инициализаторе. Тесты
передают резолвер, который возвращает `nil`, и проверяют, что функция корректно
недоступна. Подробности в `private-apis.md`.

## Раздача снимков

`DisplayInventory` публикует снимки через `SnapshotHub` — не через одно замыкание.

```swift
@MainActor
public final class SnapshotHub {
    public enum Priority: Int, Comparable { case safety = 0, hardware = 10, brightness = 20, automation = 100, ui = 1000 }
    public func subscribe(_ priority: Priority, _ handler: @escaping @MainActor (SnapshotChange) -> Void) -> SubscriptionToken
    func publish(_ change: SnapshotChange)            // вызывает подписчиков по возрастанию приоритета
}

public struct SnapshotChange: Sendable {
    public var previous: SystemSnapshot?
    public var current: SystemSnapshot
    public var displaySetChanged: Bool               // изменилась DisplaySetSignature
    public var causedByApply: Bool                   // в окне подавления ApplyCoordinator
}
```

Порядок подписчиков:

| Приоритет | Подписчик | Почему здесь |
|---|---|---|
| `safety` | `PowerWatchdog` | должен включить экран раньше всего остального |
| `hardware` | `DDCManager` (пересоздать каналы), `GammaDimmer` (переприменить гамму) | |
| `brightness` | `BrightnessRouter` (возможности, кэш) | |
| `automation` | `TriggerEngine` через `ApplyCoordinator` | только после того, как железо пересчитано |
| `ui` | `AppModel` | |

## Возможности дисплея

`DisplayCapabilities` вычисляет `BrightnessRouter` на основе данных `DDCManager` и
DisplayServices и кладёт в снимок через `DisplayInventory.updateCapabilities(_:for:)`
(без нового события `displaysReconfigured`, но с публикацией в `SnapshotHub`).

```swift
public struct DisplayCapabilities: Sendable, Equatable {
    public var brightnessMethod: BrightnessMethod     // .ddc, .displayServices, .gamma, .none
    public var ddc: DDCSupport?                       // nil — DDC нет или не сопоставлен
    public var canDisable: Bool                       // доступен PowerController и дисплей не последний
}
public struct DDCSupport: Sendable, Equatable {
    public var brightness: DDCValue?, contrast: DDCValue?, volume: DDCValue?
    public var mute: Bool?
    public var inputSource: UInt16?                   // этап 9
}
```

## Режимы

```swift
public struct ResolutionKey: Hashable, Sendable { public var width: Int; public var height: Int; public var isHiDPI: Bool }
public struct ResolutionGroup: Sendable, Identifiable {
    public var key: ResolutionKey
    public var modes: [DisplayMode]                   // по частоте, убывание
    public var isNative: Bool, isDefault: Bool, isCurrent: Bool
}
```

## Подтверждение изменений

`PendingChange` (этап 2) — общий механизм для любых ручных изменений с откатом: режим,
выключение экрана, раскладка из настроек, профиль из меню или по хоткею.

```swift
@MainActor
public final class PendingChange {
    public private(set) static var current: PendingChange?   // активное ожидание; панель наблюдает
    public init(description: ChangeDescription, displayToShowOn: CGDirectDisplayID,
                timeout: Duration, commit: @escaping @MainActor () throws -> Void,
                revert: @escaping @MainActor () throws -> Void)
    public func confirm()          // вызывает commit (например, повторное применение с .permanently)
    public func reject()           // вызывает revert
    public func cancelWithoutRevert()  // прекратить ожидание без действий (например, дисплей исчез)
    public var remaining: Duration { get }
    public func waitForOutcome(limit: Duration = .seconds(5)) async -> Outcome
}
```

Панель в `App` наблюдает за активным `PendingChange`. Одновременно активно не больше
одного; новое ручное изменение сначала подтверждает предыдущее.

## Применение конфигурации

```swift
/// Одна CG-транзакция: зеркала, режимы, координаты.
public struct ConfigurationBatch: Sendable, Equatable {
    public var unmirror: [CGDirectDisplayID]
    public var mirror: [(display: CGDirectDisplayID, source: CGDirectDisplayID)]
    public var modes: [CGDirectDisplayID: ModeSpec]
    public var origins: [CGDirectDisplayID: Point]
}

/// Сверяет снимок с желаемым состоянием профиля.
public enum ProfileVerifier {
    public static func diff(profile: Profile, assignment: Assignment, snapshot: SystemSnapshot) -> [ProfileDeviation]
}

/// Единственная точка, через которую идут все применения (меню, хоткей, правило, автоприменение, настройки).
@MainActor
public final class ApplyCoordinator {
    public private(set) var isApplying: Bool
    public func apply(_ profile: Profile, reason: ApplyReason) async throws -> ApplyReport
    public func isSuppressed(at date: Date) -> Bool     // true во время применения и 2 с после
}
public enum ApplyReason: Sendable { case manualMenu, hotkey, settings, rule(UUID), autoApply, launch }
```

`ApplyCoordinator` решает, нужно ли подтверждение: да для `manualMenu`, `hotkey`, `settings`,
если план меняет режимы или выключает дисплеи; нет для `rule`, `autoApply`, `launch`
(их безопасность обеспечивают `PowerGuard` и `PowerWatchdog`).

## Питание

```swift
public enum PowerState: String, Codable, Sendable {
    case on
    case offSkyLight          // отключён через CGSConfigureDisplayEnabled
    case offMirrorDim         // запасной путь: зеркало + яркость 0; для системы дисплей активен
}

public enum PowerGuard {
    /// Чистая проверка итогового состояния: хотя бы один дисплей on и активен.
    public static func validate(final: [CGDirectDisplayID: PowerState], snapshot: SystemSnapshot) -> Result<Void, PowerError>
}
```

`PowerGuard` ничего не выполняет: смену главного перед выключением планирует
`PowerController` (или `ProfilePlanner`), используя `ArrangementMath.makeMain`.

## Геометрия

```swift
public struct Point: Codable, Hashable, Sendable { public var x: Double; public var y: Double }   // CG-координаты, точки
public struct Size: Codable, Hashable, Sendable { public var width: Double; public var height: Double }

public enum ArrangementMath {
    public static func normalize(_ frames: [CGDirectDisplayID: CGRect], main: CGDirectDisplayID) -> [CGDirectDisplayID: Point]
    public static func makeMain(_ id: CGDirectDisplayID, frames: [CGDirectDisplayID: CGRect]) -> [CGDirectDisplayID: Point]
    public static func layout(relativeOrigins: [CGDirectDisplayID: Point], sizes: [CGDirectDisplayID: Size],
                              main: CGDirectDisplayID) -> [CGDirectDisplayID: Point]    // этап 5
    public static func snap(_ frame: CGRect, to others: [CGRect], threshold: Double) -> CGRect   // этап 7
    public static func resolveOverlaps(_ frames: [CGDirectDisplayID: CGRect], fixed: CGDirectDisplayID) -> [CGDirectDisplayID: CGRect]
}
```

`CGPoint` и `CGSize` в сохраняемых моделях не используются: их `Codable` кодирует
массив `[x, y]`, а не объект.
