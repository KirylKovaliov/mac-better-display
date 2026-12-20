# Этап 0. Каркас

**Цель:** репозиторий с Xcode-проектом (XcodeGen), локальным пакетом `DisplayCore` и пустым
приложением в строке меню. Сборка, запуск и тесты — одной командой каждая.

**Предусловия:** Xcode 27.3 в `/Applications/Xcode.app`; XcodeGen установлен
(`brew install xcodegen`: спросить пользователя, если не установлен).

## Исходное состояние репозитория

В корне лежит стартовый каркас из первой сессии: `Package.swift` (исполняемый таргет
SwiftPM), `Sources/MacBetterDisplay/{MacBetterDisplayApp,DisplayModels,DisplayStore}.swift`.
Он не собирается (нет `DisplayListView`). Пустые папки `Resources/` и `scripts/`.
Код `DisplayStore` (перечень дисплеев, режимы с `kCGDisplayShowDuplicateLowResolutionModes`,
обратный вызов перенастройки) — основа для этапа 1. На этом этапе корневой `Package.swift`
и `Sources/` удаляются, полезный код переносится в `Packages/DisplayCore` как заготовка
(этап 1 доводит его до спецификации).

## Задачи

### 0.1 Скрипты окружения

`scripts/env.sh` (подключается остальными через `source`):

```bash
#!/usr/bin/env bash
set -euo pipefail
# xcode-select может указывать на Command Line Tools; без sudo выбираем Xcode через DEVELOPER_DIR.
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export REPO_ROOT
```

- `scripts/generate.sh`: проверяет `xcodegen` (если нет — печатает `brew install xcodegen`
  и завершается с ошибкой), запускает `xcodegen generate --spec project.yml`.
- `scripts/build.sh [Debug|Release]`: `generate.sh`, затем
  `xcodebuild -project MacBetterDisplay.xcodeproj -scheme MacBetterDisplay -configuration "$CONFIG" -derivedDataPath build/DerivedData build`,
  в конце печатает путь к `.app`.
- `scripts/run.sh`: собирает Debug, завершает запущенный экземпляр по bundle ID
  (`osascript -e 'quit app id "…"'`, без `killall` по имени), открывает `.app` через `open`.
- `scripts/test.sh`: `swift test --package-path Packages/DisplayCore`, затем
  `xcodebuild test`, если у приложения появятся тесты.

Все скрипты исполняемые (`chmod +x`), проходят `bash -n`.

### 0.2 Конфигурация сборки

`Config/Base.xcconfig`:

```
BUNDLE_ID_PREFIX = dev.local
MARKETING_VERSION = 0.1.0
CURRENT_PROJECT_VERSION = 1
MACOSX_DEPLOYMENT_TARGET = 15.0
SWIFT_VERSION = 6.0
SWIFT_STRICT_CONCURRENCY = complete
CODE_SIGN_STYLE = Automatic
CODE_SIGN_IDENTITY = -
ENABLE_HARDENED_RUNTIME = NO
#include? "Local.xcconfig"
```

`Config/Local.xcconfig.example` (коммитится) и `Config/Local.xcconfig` (в `.gitignore`):

```
// Скопируйте в Local.xcconfig и впишите свой Team ID (Xcode → Settings → Accounts).
// Без него сборка подписывается ad-hoc, и разрешение Accessibility сбрасывается после каждой сборки.
DEVELOPMENT_TEAM = XXXXXXXXXX
CODE_SIGN_IDENTITY = Apple Development
BUNDLE_ID_PREFIX = io.github.yourname
```

### 0.3 `project.yml`

```yaml
name: MacBetterDisplay
options:
  deploymentTarget:
    macOS: "15.0"
  developmentLanguage: en
  createIntermediateGroups: true
  generateEmptyDirectories: true
configFiles:
  Debug: Config/Base.xcconfig
  Release: Config/Base.xcconfig
packages:
  DisplayCore:
    path: Packages/DisplayCore
  # KeyboardShortcuts добавляется только на этапе 6: объявленный пакет xcodebuild скачивает,
  # даже если таргет его не использует.
targets:
  MacBetterDisplay:
    type: application
    platform: macOS
    # Настройки уровня таргета (пресеты XcodeGen) перекрывают уровень проекта,
    # поэтому xcconfig подключаем и здесь.
    configFiles:
      Debug: Config/Base.xcconfig
      Release: Config/Base.xcconfig
    sources:
      - App/Sources
      - App/Resources
    dependencies:
      - package: DisplayCore
    info:
      path: App/Info.plist
      properties:
        CFBundleDisplayName: MacBetterDisplay
        LSUIElement: true
        LSApplicationCategoryType: public.app-category.utilities
        NSHumanReadableCopyright: "MIT License"
    entitlements:
      path: App/MacBetterDisplay.entitlements
      properties: {}        # без песочницы
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: $(BUNDLE_ID_PREFIX).MacBetterDisplay
        ASSETCATALOG_COMPILER_APPICON_NAME: AppIcon
schemes:
  MacBetterDisplay:
    build:
      targets:
        MacBetterDisplay: all
    run:
      config: Debug
```

`App/Info.plist` генерируется XcodeGen и коммитится. Строки интерфейса — в
`App/Resources/Localizable.xcstrings` (String Catalog; английский — язык разработки,
русский — перевод). В `Info.plist` добавить `CFBundleLocalizations: [en, ru]`. В DisplayCore
строк для пользователя нет (правило в `core-api.md`), поэтому `defaultLocalization` в его
`Package.swift` не нужен.

### 0.4 Пакет `DisplayCore`

`Packages/DisplayCore/Package.swift`:

```swift
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DisplayCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "DisplayCore", targets: ["DisplayCore"]),
        .executable(name: "mbd-probe", targets: ["mbd-probe"]),
    ],
    targets: [
        .target(name: "DisplayCore"),
        .executableTarget(name: "mbd-probe", dependencies: ["DisplayCore"]),
        .testTarget(name: "DisplayCoreTests", dependencies: ["DisplayCore"],
                    resources: [.copy("Fixtures")]),
    ]
)
```

- `Sources/DisplayCore/Support/Log.swift`:
  `enum Log { static let inventory = Logger(subsystem: "MacBetterDisplay", category: "inventory") … }`
  с категориями `inventory`, `modes`, `power`, `ddc`, `brightness`, `profiles`, `triggers`,
  `hotkeys`, `privateAPI`.
- `Sources/DisplayCore/Support/PrivateSymbols.swift`: `PrivateLibrary`, `SymbolResolver`,
  `DlsymResolver` из `private-apis.md`.
- `Sources/DisplayCore/Support/AppSettings.swift`: обёртка над `UserDefaults` с ключами из
  `data-model.md` (пока только каркас и `AppSettings.Key`).
- `Sources/mbd-probe/main.swift`: пока печатает версию и `help`.
- `Tests/DisplayCoreTests/SmokeTests.swift` на Swift Testing (`import Testing`, `@Test`),
  папка `Fixtures/` с `.gitkeep`.

### 0.5 Приложение

- `App/Sources/MacBetterDisplayApp.swift`: `@main struct MacBetterDisplayApp: App` с
  `MenuBarExtra("MacBetterDisplay", systemImage: "display.2") { MenuContent() }`,
  `.menuBarExtraStyle(.window)`, и `Settings { SettingsView() }` (заглушка).
- `App/Sources/AppDelegate.swift`: `final class AppDelegate: NSObject, NSApplicationDelegate`,
  подключён через `@NSApplicationDelegateAdaptor(AppDelegate.self)` в `App`. Нужен для
  `applicationDidFinishLaunching` (запуск с Option — этап 3), `applicationWillTerminate`
  (восстановление гаммы — этап 4, включение отключённых дисплеев — этап 3) и
  `applicationShouldTerminateAfterLastWindowClosed` → `false`.
- `App/Sources/AppModel.swift`: `@MainActor @Observable final class AppModel` — пока пустой.
  Создаётся один раз в `AppDelegate` (чтобы делегат и сцены видели один и тот же объект),
  передаётся во вьюхи через `.environment`.
- `MenuContent`: заголовок, разделитель, «Настройки…» (`SettingsLink`), «Выйти»
  (`NSApplication.shared.terminate(nil)`, сочетание ⌘Q).
- Для окна настроек у приложения без Dock: при открытии вызывать
  `NSApp.activate()`; если окно всё равно оказывается позади — временно
  `NSApp.setActivationPolicy(.regular)` пока окно открыто, и `.accessory` после закрытия
  (детали на этапе 7).
- `App/Resources/Assets.xcassets` с пустым `AppIcon`.

### 0.6 Репозиторий

- `.gitignore`: `build/`, `*.xcodeproj/` (генерируется), `.build/`, `.swiftpm/`,
  `DerivedData/`, `Config/Local.xcconfig`, `.DS_Store`, `xcuserdata/`.
- `LICENSE`: MIT. Имя правообладателя спросить у пользователя перед коммитом.
- `THIRD_PARTY_NOTICES.md`: заголовок и пустой список (заполняется при заимствовании кода).
- `README.md`: что это, требования (macOS 15, Apple Silicon, Xcode, XcodeGen), как собрать
  (`scripts/build.sh`), ссылка на `docs/PLAN.md`.
- Удалить корневые `Package.swift`, `Sources/`, `Resources/` после переноса кода.

## Критерии приёмки

- [ ] `scripts/generate.sh` создаёт `MacBetterDisplay.xcodeproj`; повторный запуск ничего
      не меняет в отслеживаемых файлах.
- [ ] `scripts/build.sh` и `scripts/build.sh Release` завершаются успешно, без
      предупреждений строгого параллелизма.
- [ ] `scripts/test.sh` зелёный.
- [ ] `swift run --package-path Packages/DisplayCore mbd-probe help` печатает справку.
- [ ] **[пользователь]** После `scripts/run.sh` в строке меню есть иконка, в Dock — нет;
      меню открывается; «Настройки…» открывает окно поверх остальных; «Выйти» закрывает.
- [ ] `git status` после сборки чистый (всё сгенерированное в `.gitignore`).

## Подводные камни

- `xcodebuild` с Command Line Tools не работает: всегда через `scripts/env.sh`.
- При первом запуске `xcodebuild` может потребовать `xcodebuild -runFirstLaunch` или
  принятия лицензии (`sudo xcodebuild -license`): это делает пользователь.
- `#include? "Local.xcconfig"` — опциональное включение; без файла сборка должна идти
  с ad-hoc подписью.
- В Swift 6 точка входа `@main` у `App` уже на `MainActor`; не создавать сервисы в
  `static` контекстах без изоляции.
