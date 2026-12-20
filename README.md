# MacBetterDisplay

Меню-утилита для macOS: режимы дисплеев, раскладка, профили с автоприменением,
выключение встроенного экрана, яркость и громкость по DDC/CI, глобальные горячие
клавиши. Хобби-проект, цель — заменять нужную часть BetterDisplay.

**Проект в разработке.** Порядок разработки и архитектура — в [`docs/PLAN.md`](docs/PLAN.md).

## Требования

- Apple Silicon, macOS 15+
- Xcode (текущая версия разработки — 27.3)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)

## Сборка и запуск

```bash
scripts/generate.sh            # сгенерировать MacBetterDisplay.xcodeproj
scripts/build.sh [Debug|Release]
scripts/run.sh                 # собрать Debug и запустить
scripts/test.sh                # тесты Packages/DisplayCore
```

Подпись по умолчанию — ad-hoc. Для подписи Personal Team (нужно для стабильных
разрешений Accessibility) скопируйте `Config/Local.xcconfig.example` в
`Config/Local.xcconfig` и впишите свой Team ID.
