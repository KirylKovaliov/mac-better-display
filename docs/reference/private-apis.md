# Приватные и недокументированные API

Все функции ниже загружаются во время выполнения через `dlopen` + `dlsym`. Никаких
`@_silgen_name`, bridging-заголовков с объявлениями приватных функций и линковки с
приватными фреймворками: если символа нет, мы должны узнать об этом без падения.

Наличие символов на macOS 27.3 проверено, см. `hardware.md`. Сигнатуры взяты из открытых
проектов (MonitorControl, m1ddc, DisableMonitor, displayplacer) и не гарантированы Apple.
При любом расхождении поведения записывайте находку сюда.

## Загрузчик

`Packages/DisplayCore/Sources/DisplayCore/Support/PrivateSymbols.swift`:

```swift
import Darwin

enum PrivateLibrary: String {
    case skyLight        = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
    case displayServices = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
    case coreDisplay     = "/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay"
    case ioKit           = "/System/Library/Frameworks/IOKit.framework/IOKit"

    /// macOS 27 перенёс CoreDisplay из PrivateFrameworks в публичную директорию; на
    /// старых системах резервируется старый путь. Найденное записываем сюда.
    var alternatePaths: [String] {
        switch self {
        case .coreDisplay: ["/System/Library/PrivateFrameworks/CoreDisplay.framework/CoreDisplay"]
        default: []
        }
    }
}

public protocol SymbolResolver: Sendable {
    func resolve(_ name: String, in library: PrivateLibrary) -> UnsafeMutableRawPointer?
}

/// Боевой резолвер. Хэндлы dlopen не закрываются: библиотеки системные.
public struct DlsymResolver: SymbolResolver {
    public init() {}
    public func resolve(_ name: String, in library: PrivateLibrary) -> UnsafeMutableRawPointer? {
        for path in [library.rawValue] + library.alternatePaths {
            if let handle = dlopen(path, RTLD_LAZY | RTLD_LOCAL), let sym = dlsym(handle, name) {
                return sym
            }
        }
        Log.privateAPI.error("Missing symbol \(name, privacy: .public) in \(library.rawValue, privacy: .public)")
        return nil
    }
}

extension SymbolResolver {
    func load<T>(_ name: String, from library: PrivateLibrary, as type: T.Type) -> T? {
        resolve(name, in: library).map { unsafeBitCast($0, to: type) }
    }
}
```

- Каждый сервис с приватными API получает `SymbolResolver` в инициализаторе (по умолчанию
  `DlsymResolver()`) и загружает свои функции один раз, в `init`, в хранимые свойства.
  Никаких глобальных `static let`: иначе тест не сможет подменить загрузку.
- Тесты передают резолвер, возвращающий `nil` (или только часть символов), и проверяют,
  что функция недоступна, а приложение работает.
- Для каждой группы функций есть `isAvailable`, по которому UI скрывает функцию и пишет
  причину в диагностику.

## SkyLight: включение и выключение дисплея

```swift
typealias CGSConfigureDisplayEnabledFn =
    @convention(c) (CGDisplayConfigRef?, CGDirectDisplayID, Bool) -> CGError
// resolver.load("CGSConfigureDisplayEnabled", from: .skyLight, as: CGSConfigureDisplayEnabledFn.self)
```

Использование: внутри транзакции CoreGraphics.

```swift
var config: CGDisplayConfigRef?
guard CGBeginDisplayConfiguration(&config) == .success else { throw … }
let err = configureEnabled(config, displayID, false)
guard err == .success else { CGCancelDisplayConfiguration(config); throw … }
CGCompleteDisplayConfiguration(config, .forSession)   // НЕ .permanently
```

Известное поведение (проверено спаиками этапа 3, 2026-12-22, подробности — `hardware.md`):

- Отключённый дисплей исчезает из `CGGetActiveDisplayList` **и из** `CGGetOnlineDisplayList`
  (исключение — когда он остался последним дисплеем: в online висит, но тёмный). Поэтому
  ID отключённых дисплеев и их `DisplayIdentity` мы храним сами (в памяти и в
  `UserDefaults`), иначе включить обратно будет нечего.
- Для включения обратно — тот же вызов с `true`: ID сохраняется, режим прежний, зеркало
  восстанавливается системой само. `CGSGetDisplayList` / `SLSGetDisplayList` (сигнатура
  `@convention(c) (UInt32, UnsafeMutablePointer<CGDirectDisplayID>?, UnsafeMutablePointer<UInt32>?) -> CGError`)
  не понадобился; оставить как резерв на случай смены поведения.
- **Неактивного участника зеркала можно отключать, не снимая зеркалирования** — гаснет
  только он, набор и зеркало восстанавливаются при включении (S1). Снятие зеркалирования
  (`CGConfigureDisplayMirrorOfDisplay(config, id, kCGNullDirectDisplay)`) отдельной
  транзакцией нужно только если отключаем **активного** мастера набора (не проверяено —
  снимать по умолчанию; после снятия macOS переназначает главный экран сам).
- Отключить можно и главный дисплей: `main` переезжает на другой активный автоматически,
  при возврате — обратно (S2). Явный `makeMain` оставляем, чтобы выбирать, какой дисплей
  станет главным.
- Сон/пробуждение отключённое состояние не сбрасывают; **если внешних не осталось, macOS
  встроенный сама не включает** — отсюда `reenableOnQuit` по умолчанию вкл и сторож.
- Закрытая крышка уже «выключает» встроенный экран системно: в этом состоянии наше
  отключение не нужно и не применяется.

## DisplayServices: яркость встроенного экрана

```swift
typealias DSGetBrightnessFn       = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
typealias DSSetBrightnessFn       = @convention(c) (CGDirectDisplayID, Float) -> Int32
typealias DSCanChangeBrightnessFn = @convention(c) (CGDirectDisplayID) -> Bool
```

- Возвращаемое значение `0` — успех. Яркость 0.0…1.0.
- Работает для встроенного экрана и для дисплеев Apple (Studio Display, Pro Display XDR).
  Для остальных `CanChangeBrightness` возвращает `false`.
- `DisplayServicesBrightnessChanged` на macOS 27.3 **отсутствует**. Чтобы следить за
  изменением яркости встроенного экрана (синхронизация внешних с встроенным),
  опрашиваем `GetBrightness` раз в секунду, только когда синхронизация включена.
- Яркость 0.0 у встроенного экрана не гасит подсветку полностью на всех моделях. Для
  запасного пути «выключения» это приемлемо: экран зеркалирует внешний.

## CoreDisplay: словарь информации о дисплее

```swift
typealias CDCreateInfoDictionaryFn = @convention(c) (CGDirectDisplayID) -> Unmanaged<CFDictionary>?
// результат по правилу Create: takeRetainedValue()
```

Полезные ключи (проверено, см. `hardware.md`): `IODisplayLocation` (путь фреймбуфера в
IORegistry), `kCGDisplayUUID`, `DisplayVendorID`, `DisplayProductID`, `DisplaySerialNumber`,
`DisplayYearManufacture`, `DisplayWeekManufacture`, `DisplayProductName` (словарь
локализаций), `kDisplayTransportType`, `kCGDisplayIsVirtualDevice`, `kCGDisplayIsAirPlay`.

Находка (macOS 27.3): фреймворк переехал — файл лежит в
`/System/Library/Frameworks/CoreDisplay.framework/`, старый путь в `PrivateFrameworks`
`dlopen` больше не открывает (`not in dyld cache`), поэтому у `.coreDisplay` два пути
в `PrivateLibrary.alternatePaths`. `IOService:/…/IOMobileFramebufferShim` из
`IODisplayLocation` резолвится `IORegistryEntryFromPath` без вариантов.

## IOKit: IOAVService (DDC на Apple Silicon)

Функции экспортируются из IOKit, но не объявлены в заголовках.

```swift
typealias IOAVServiceCreateWithServiceFn =
    @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?          // Create rule
typealias IOAVServiceReadI2CFn =
    @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
    // (service, chipAddress, offset, outputBuffer, outputBufferSize)
typealias IOAVServiceWriteI2CFn =
    @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeRawPointer, UInt32) -> IOReturn
    // (service, chipAddress, dataAddress, inputBuffer, inputBufferSize)
```

Подробности протокола и сопоставления сервисов с дисплеями: `ddc.md`.

## Публичные API, которые легко принять за приватные

- `CGDisplayCreateUUIDFromDisplayID` — публичный, объявлен в ColorSync
  (`import ColorSync`), в CoreGraphics символа нет.
- `CGDisplayModeGetIOFlags` — публичный; флаги `kDisplayModeNativeFlag = 0x0200_0000`,
  `kDisplayModeDefaultFlag = 0x0000_0004` (IOKit graphics types). Используются, чтобы
  отметить родной и рекомендуемый режимы.
- `IORegistryEntryCreateCFProperty`, `IOServiceMatching("DCPAVServiceProxy")` — публичные.

## Подпись и hardened runtime

Приватные фреймворки Apple подписаны Apple, поэтому `dlopen` проходит library validation
даже с hardened runtime. Hardened runtime в проекте выключен (нотаризация не нужна), но
его включение не должно ломать загрузку. Песочница несовместима с этими API: не включать.
