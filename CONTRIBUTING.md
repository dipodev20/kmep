# Contributing to KMEP / Как помочь проекту

## Pull request consent / Согласие для pull request

**EN:** A pull request is accepted only with the author's written consent
allowing the contribution to be used by the project author, including in the
owner's closed-source applications. Do not open a pull request if you do not
agree to these terms.

**RU:** Pull request принимается только с письменным согласием автора на
использование кода и в закрытых приложениях владельца. Если вы не согласны с
этими условиями, не открывайте pull request.

## License / Лицензия

By contributing you agree that your contributions are licensed under
GPL-3.0-or-later, same as the rest of the project. The owner may additionally
use accepted contributions in the owner's closed-source applications under the
written consent above.

Отправляя вклад, вы соглашаетесь, что он распространяется на условиях
GPL-3.0-or-later, как и остальной проект. Владелец дополнительно может
использовать принятый вклад в закрытых приложениях владельца на основании
письменного согласия выше.

## Repository layout / Структура

- `dart/` — pure-Dart package (`lib/`, `test/`, `tool/`, `example/`).
- `flutter_integration/` — WebView JS runtime for Flutter.
- `kmep_harness/` — on-device smoke-test harness.
- `backend/` — optional unused-by-library yt-dlp fallback prototype.
- `docs/` — architecture, handoff and discoverability materials.

## Setup / Настройка

```bash
git clone https://github.com/dipodev20/kmep
cd kmep/dart
dart pub get
dart analyze
dart test
```

The workflow runs exactly these commands (`dart pub get`, `dart analyze`,
`dart test`). Keep the suite green and do not disable checks or delete tests.

## Current extraction defaults / Текущие клиенты

Stream extraction defaults to **VISIONOS** (primary) and **IOS_PRODUCER**
(fallback), with an **HLS fallback** from the same VISIONOS response before
`IOS_PRODUCER` and a VISIONOS visitorData retry. Other InnerTube configs in
`ClientRegistry` are legacy/experimental and are not the default priority
order. Do not present legacy clients as production defaults in docs.

## Before opening a PR / Перед PR

1. `dart analyze` — zero issues.
2. `dart test` — all tests pass.
3. `dart format lib test example tool`.
4. New public API needs a doc comment; extraction changes need a test against
   a recorded fixture or deterministic mock.
5. Update `README.md`, `dart/README.md`, `llms.txt`, `CHANGELOG.md`,
   `dart/CHANGELOG.md` and `docs/` when behavior or defaults change.

## Reporting bugs / Баги

Include the method and arguments, expected vs actual result,
`Kmep.lastPoTokenError` if PO tokens are involved, platform/runtime, and
whether the same video works in yt-dlp or another client on the same network.

## Code style / Стиль

- `dart format` defaults, `lints/recommended`.
- Comments explain why, not what.
- Public docs are kept in English and Russian where practical.
- GPL header goes on every source file.
