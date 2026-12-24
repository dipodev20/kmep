# kmep

[![Dart CI](https://github.com/dipodev20/kmep/actions/workflows/dart_ci.yml/badge.svg)](https://github.com/dipodev20/kmep/actions/workflows/dart_ci.yml)
[![License: GPLv3](https://img.shields.io/badge/license-GPLv3-blue.svg)](../LICENSE)

Pure-Dart YouTube extraction library for Flutter and Dart applications.
See the [repository README](../README.md) for the full overview and integration guide.

## Install

Release **0.5.1** is available on pub.dev:

```yaml
dependencies:
  kmep: ^0.5.1
```

Or pin the GitHub tag:

```yaml
dependencies:
  kmep:
    git:
      url: https://github.com/dipodev20/kmep
      ref: v0.5.1
      path: dart
```

## Quick start

```dart
import 'package:kmep/kmep.dart';

final kmep = Kmep.withOnDevicePoToken(
  jsRuntime: myPlayerJsRuntime,   // see ../flutter_integration or NodeProcessJsRuntime
  potJsRuntime: myBotGuardRuntime,
  fetchText: (url) => http.get(Uri.parse(url)).then((r) => r.body),
);

final video = await kmep.getVideo('dQw4w9WgXcQ');
final results = await kmep.search('lofi hip hop');
```

Runnable version: [`example/example.dart`](example/example.dart).

## Clients and fallback

Default stream extraction uses **VISIONOS** as the primary client and
**IOS_PRODUCER** as the fallback; if VISIONOS direct tracks are rejected,
KMEP tries the HLS master from the same response, then `IOS_PRODUCER`, then
retries VISIONOS with rotated `visitorData`. Legacy/experimental client
configs in `ClientRegistry` are not the default priority order. Stream
candidates are Range-validated and returned in fallback order; a `TIMEOUT`
triggers one cold retry without cache.

## Layout

```
lib/
├── kmep.dart              # public export barrel — start here
└── src/
    ├── kmep_client.dart   # the Kmep facade
    ├── models/            # VideoInfo, KMEPStream, VideoSearchResult, ...
    ├── search/            # search + shorts feed
    ├── channel/           # channels + playlists (browse endpoint)
    ├── comments/          # comments + thread replies (next endpoint)
    ├── clients/           # InnerTube client + per-client configs
    ├── parsers/           # player response parsing
    ├── resolvers/         # signature/n-parameter resolution (player.js)
    ├── runtimes/          # NodeProcessJsRuntime (server/CLI JsRuntime)
    └── core/              # orchestrator, PO tokens, cache, remote config
```

## Development

```
dart pub get
dart analyze
dart test
```

Diagnostic tools that hit live YouTube are in `tool/` (not part of the public
API). See `../docs/AGENT_HANDOFF.md` for the current technical handoff.

## Application on KMEP

**Vidora** — an unofficial Android client built on KMEP: https://dipodev20.github.io/vidora-app/ (APK downloads are on the site). Vidora is not affiliated with YouTube or Google. Vidora's source code is closed.

## License

GPL-3.0-or-later. Derivatives must remain open under GPLv3 and credit this project.

---

# kmep (по-русски)

Чистая Dart-библиотека извлечения данных YouTube для Flutter и Dart-приложений. Полное описание и интеграция — в [README репозитория](../README.md).

Релиз **0.5.1** доступен на pub.dev (`kmep: ^0.5.1`) и по тегу GitHub `v0.5.1`.

Клиенты по умолчанию: **VISIONOS** (основной), **IOS_PRODUCER** (запасной) и **HLS-фолбэк** из ответа VISIONOS; при отклонении прямых потоков порядок: HLS → `IOS_PRODUCER` → повтор VISIONOS с новым `visitorData`. Остальные конфигурации InnerTube в `ClientRegistry` не являются основным порядком приоритета. Кандидаты проверяются Range-запросами; при `TIMEOUT` выполняется один холодный повтор без кэша.

Приложение на KMEP: **Vidora** — неофициальный Android-клиент, https://dipodev20.github.io/vidora-app/ (APK доступен на сайте). Исходный код Vidora закрыт.

Лицензия: GPL-3.0-or-later.
