<p align="center">
  <img src="branding/cover.png" width="640" alt="KMEP" />
</p>

<p align="center">
  <a href="https://github.com/dipodev20/kmep/actions/workflows/dart_ci.yml">
    <img src="https://github.com/dipodev20/kmep/actions/workflows/dart_ci.yml/badge.svg" alt="Dart CI" />
  </a>
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPLv3-0078D7?style=for-the-badge&logo=gnu" alt="License: GPLv3" /></a>
  <a href="https://pub.dev/packages/kmep"><img src="https://img.shields.io/pub/v/kmep?style=for-the-badge&logo=dart&logoColor=white" alt="pub.dev version" /></a>
  <a href="https://github.com/dipodev20/kmep/stargazers"><img src="https://img.shields.io/github/stars/dipodev20/kmep?style=for-the-badge&logo=github&color=FFD700" alt="Stars" /></a>
</p>

# KMEP

KMEP is a pure-Dart YouTube extraction library for Flutter and Dart applications.
It talks to YouTube's InnerTube endpoints and returns typed results for video
metadata, stream bundles, search, channels, playlists and comments — with no
JVM, no Python runtime and no backend server required.

Current release: **0.6.1** (`GPL-3.0-or-later`).

## Clients and fallback

The default stream-bundle pipeline is built around two clients and an HLS
fallback:

- **VISIONOS** — primary client, keyless direct URLs, up to 2160p where offered.
- **IOS_PRODUCER** — fallback client, keyless H.264/mp4a streams up to 1080p.
- **HLS fallback** — if VISIONOS direct tracks are rejected (for example HTTP
  403 or failed Range validation), KMEP first tries the HLS master from the
  same VISIONOS response, then `IOS_PRODUCER`, then retries VISIONOS with
  rotated `visitorData` (limited retries).

Other InnerTube configurations in `ClientRegistry` (`ANDROID_VR`, `IOS`, `WEB`,
`WEB_SAFARI`, `TV`) are kept for experiments and explicit `RemoteConfig`
overrides; they are not the default priority order.

Stream-bundle pipeline details:

- clients are raced in parallel within a 15 s total budget;
- up to three validated candidates are returned in fallback order;
- all tracks are exposed for manual quality selection;
- candidates are checked with `Range: bytes=0-` and a 1 MiB tail probe;
- one cold retry is performed on `TIMEOUT` without cached bundle, metadata,
  PO-token or `player.js` state; the error is surfaced only if the second
  attempt also fails.

`player.js` signature/`n` resolution (via a WebView or Node.js runtime) and
on-device BotGuard PO tokens remain available for clients/configurations that
need them. Search, channels, playlists and comments use the unauthenticated
WEB InnerTube endpoints over plain Dart HTTP.

## Installation

From pub.dev (0.6.1):

```yaml
dependencies:
  kmep: ^0.6.1
```

Or pin the GitHub release tag:

```yaml
dependencies:
  kmep:
    git:
      url: https://github.com/dipodev20/kmep
      ref: v0.6.1
      path: dart
```

```dart
import 'package:kmep/kmep.dart';

final kmep = Kmep.withOnDevicePoToken(
  jsRuntime: WebViewJsRuntime(),
  potJsRuntime: WebViewJsRuntime(),
  fetchText: myHttpGetText,
);

final video = await kmep.getVideo('dQw4w9WgXcQ');
final results = await kmep.search('lofi hip hop');
```

For plain Dart/server targets use `NodeProcessJsRuntime` from the package; for
Flutter use `WebViewJsRuntime` from `flutter_integration/`.

A runnable plain-Dart example is included in the published package:
[`dart/example/example.dart`](dart/example/example.dart).

## Features

- Video metadata and typed stream candidates with HLS fallback.
- Parallel client race with runtime-tunable `RemoteConfig`.
- Range validation of returned stream URLs.
- On-device `player.js` execution and BotGuard PO token support.
- Typed search results, Shorts feed (`shortsFeed`) and swipe sequence (`shortsSequence`).
- Age/shorts/tri-state flags: `VideoSearchResult.isShort` (`bool`), `VideoInfo.isShort` (`bool?`), `StreamBundle.isShortsEligible` (`bool?`).
- Channels, playlists, comments and thread replies.
- Built-in cache, negative cache and single cold retry on timeout.

## Application on KMEP

**Vidora** — an unofficial Android client built on KMEP: https://dipodev20.github.io/vidora-app/ (APK downloads are available on that site). Vidora is not affiliated with YouTube or Google. Vidora's source code is open under GPL-3.0-or-later: https://github.com/dipodev20/vidora-app (Flutter app in `app/`).

## Limitations

- YouTube changes its endpoints and client behavior regularly; extraction can
  break or degrade and may need a release or configuration update.
- Network and region availability depend on YouTube and your IP reputation;
  availability and stability are not guaranteed.
- `player.js` execution requires a real JavaScript engine supplied by the host
  application.
- Pre-1.0: APIs may still change between minor versions.

## License

GPL-3.0-or-later — see [LICENSE](LICENSE). Derivatives must remain open under
GPLv3 and credit this project.

---

# KMEP (по-русски)

KMEP — библиотека извлечения данных YouTube на чистом Dart для Flutter и Dart-приложений. Она обращается к InnerTube-эндпоинтам YouTube и возвращает типизированные данные: метаданные видео, наборы потоков, поиск, каналы, плейлисты и комментарии. JVM, Python-рантайм и собственный сервер не нужны.

Текущий релиз: **0.6.1** (`GPL-3.0-or-later`).

## Клиенты и запасной вариант

По умолчанию используется потоковый пайплайн с двумя клиентами и HLS-фолбэком:

- **VISIONOS** — основной клиент, прямые ссылки без API-ключа, до 2160p при наличии.
- **IOS_PRODUCER** — запасной клиент, H.264/mp4a до 1080p, без API-ключа.
- **HLS-фолбэк** — если прямые потоки VISIONOS отклонены (HTTP 403, провал Range-проверки и т.п.), KMEP сначала пробует HLS-мастер из того же ответа VISIONOS, затем `IOS_PRODUCER`, затем повторяет VISIONOS с новым `visitorData` (ограниченное число попыток).

Остальные конфигурации InnerTube в `ClientRegistry` (`ANDROID_VR`, `IOS`, `WEB`, `WEB_SAFARI`, `TV`) оставлены для экспериментов и явных переопределений через `RemoteConfig`; это не основной порядок приоритета.

Особенности пайплайна:

- клиенты опрашиваются параллельно в пределах общего бюджета 15 с;
- возвращаются до трёх проверенных кандидатов в порядке фолбэка;
- все дорожки доступны для ручного выбора качества;
- кандидаты проверяются через `Range: bytes=0-` и проверку хвоста на 1 MiB;
- при `TIMEOUT` делается один холодный повтор без кэша bundle, метаданных, PO-токена и состояния `player.js`; ошибка показывается только после второй неудачи.

Разрешение подписей/`n` через `player.js` (WebView или Node.js) и генерация BotGuard PO-токенов на устройстве остаются доступны для клиентов и конфигураций, которым они нужны. Поиск, каналы, плейлисты и комментарии работают через неавторизованные WEB-эндпоинты InnerTube обычным HTTP-клиентом Dart.

## Установка

С pub.dev (0.6.1):

```yaml
dependencies:
  kmep: ^0.6.1
```

Или через тег GitHub:

```yaml
dependencies:
  kmep:
    git:
      url: https://github.com/dipodev20/kmep
      ref: v0.6.1
      path: dart
```

Для Flutter используйте `WebViewJsRuntime` из `flutter_integration/`, для Dart/CLI — `NodeProcessJsRuntime` из пакета.

Запускаемый пример на чистом Dart включён в опубликованный пакет: [`dart/example/example.dart`](dart/example/example.dart).

## Приложение на KMEP

**Vidora** — неофициальный Android-клиент на KMEP: https://dipodev20.github.io/vidora-app/ (APK доступен на сайте). Vidora не аффилирована с YouTube или Google. Исходный код Vidora открыт под GPL-3.0-or-later: https://github.com/dipodev20/vidora-app.

## Ограничения

- YouTube регулярно меняет эндпоинты и поведение клиентов; извлечение может ломаться или деградировать и требовать обновления релиза или конфигурации.
- Доступность зависит от сети, региона и репутации IP; стабильность не гарантируется.
- Для `player.js` нужно настоящее JavaScript-окружение, которое предоставляет приложение-хост.
- Pre-1.0: API может меняться между минорными версиями.

## Лицензия

GPL-3.0-or-later — см. [LICENSE](LICENSE). Производные работы должны оставаться открытыми под GPLv3 с указанием авторства проекта.
