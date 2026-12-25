# KMEP technical handoff / Техническая памятка

## English

### Current architecture (v0.5.2)

- `Kmep` facade in `dart/lib/src/kmep_client.dart` wraps `ExtractionOrchestrator`.
- Stream extraction uses `StreamBundleExtractor`:
  - default clients: **VISIONOS** primary and **IOS_PRODUCER** fallback
    (`RemoteConfig.clientPriority`, `fallbackNoPoClients`);
  - clients raced in parallel within a 15 s total budget;
  - candidates validated with `Range: bytes=0-` and a 1 MiB tail probe;
  - up to three validated candidates returned in fallback order; all tracks
    exposed for manual quality selection;
  - fallback on rejected VISIONOS direct tracks: HLS master from the same
    VISIONOS response → `IOS_PRODUCER` → VISIONOS retry with rotated
    `visitorData`;
  - one cold retry on `TIMEOUT` without bundle/metadata/PO-token/player.js
    cache; all-client timeouts are classified as TIMEOUT; the error is shown
    after the second failure.
- `ClientRegistry` also contains legacy/experimental configs (`ANDROID_VR`,
  `IOS`, `WEB`, `WEB_SAFARI`, `TV`) for explicit `RemoteConfig` overrides;
  they are not the default priority order.
- `player.js` signature/`n` resolution and on-device BotGuard PO tokens remain
  available for configurations that need them. Flutter uses
  `WebViewJsRuntime` (`flutter_integration/`); plain Dart uses
  `NodeProcessJsRuntime`.
- Search, channels, playlists and comments use unauthenticated WEB InnerTube
  endpoints over `package:http`.

### Build and tests

Run from `dart/`:

```bash
dart pub get
dart analyze
dart test
```

These are the same commands as `.github/workflows/dart_ci.yml`. Keep checks and
tests enabled. Record new live findings in this document without including
private tokens, IP addresses or personal files.

### Limits

- YouTube changes clients/endpoints frequently.
- Network/region/IP reputation affects availability; do not publish unverified
  success-rate claims.
- Pre-1.0 API may change between minor versions.

## Русский

### Текущая архитектура (v0.5.2)

- Фасад `Kmep` (`dart/lib/src/kmep_client.dart`) оборачивает `ExtractionOrchestrator`.
- Извлечение потоков идёт через `StreamBundleExtractor`:
  - клиенты по умолчанию: **VISIONOS** (основной) и **IOS_PRODUCER** (запасной)
    (`RemoteConfig.clientPriority`, `fallbackNoPoClients`);
  - параллельная гонка клиентов в пределах общего бюджета 15 с;
  - проверка кандидатов через `Range: bytes=0-` и хвостовую проверку 1 MiB;
  - до трёх проверенных кандидатов в порядке фолбэка; все дорожки доступны
    для ручного выбора качества;
  - при отклонении прямых потоков VISIONOS: HLS-мастер из того же ответа
    VISIONOS → `IOS_PRODUCER` → повтор VISIONOS с новым `visitorData`;
  - один холодный повтор при `TIMEOUT` без кэша bundle, метаданных, PO-токена
    и `player.js`; таймауты всех клиентов классифицируются как TIMEOUT;
    ошибка показывается только после второй неудачи.
- В `ClientRegistry` остаются устаревшие/экспериментальные конфигурации
  (`ANDROID_VR`, `IOS`, `WEB`, `WEB_SAFARI`, `TV`) для явных переопределений
  через `RemoteConfig`; они не являются основным порядком приоритета.
- Разрешение подписей/`n` через `player.js` и BotGuard PO-токены на устройстве
  доступны для конфигураций, которым они нужны. Во Flutter используется
  `WebViewJsRuntime` (`flutter_integration/`), в чистом Dart —
  `NodeProcessJsRuntime`.
- Поиск, каналы, плейлисты и комментарии работают через неавторизованные
  WEB-эндпоинты InnerTube поверх `package:http`.

### Сборка и тесты

Из `dart/`:

```bash
dart pub get
dart analyze
dart test
```

Это те же команды, что в `.github/workflows/dart_ci.yml`. Не отключать
проверки и тесты. Новые наблюдения записывать сюда без приватных токенов,
IP-адресов и личных файлов.

### Ограничения

- YouTube часто меняет клиентов и эндпоинты.
- Доступность зависит от сети, региона и репутации IP; не публиковать
  непроверенные обещания процента успеха.
- API до 1.0 может меняться между минорными версиями.

### Приложение на KMEP

**Vidora** — неофициальный Android-клиент, сайт: https://dipodev20.github.io/vidora-app/ (APK на сайте). Исходный код Vidora закрыт. / **Vidora** is an unofficial Android client, site: https://dipodev20.github.io/vidora-app/ (APK on the site). Vidora's source code is closed.
