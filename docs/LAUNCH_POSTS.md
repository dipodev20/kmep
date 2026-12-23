# Launch posts / Посты о релизе

## Русский (v0.5.0)

KMEP 0.5.0 — библиотека извлечения данных YouTube на чистом Dart.

- Основной клиент VISIONOS, запасной IOS_PRODUCER, при отклонении прямых
  потоков — HLS-фолбэк из ответа VISIONOS.
- Параллельная гонка клиентов, Range-проверка кандидатов, до трёх проверенных
  кандидатов в порядке фолбэка и все дорожки для ручного выбора качества.
- Один холодный повтор при TIMEOUT без кэша; ошибка только после второй неудачи.
- `player.js` и BotGuard PO-токены на устройстве — для конфигураций, которым
  они нужны.
- Поиск, каналы, плейлисты и комментарии — типизированный Dart API.
- Без JVM, Python-рантайма и собственного сервера. GPL-3.0-or-later.

Установка: pub.dev `kmep: ^0.5.0` или GitHub-тег `v0.5.0`.
GitHub: https://github.com/dipodev20/kmep

Приложение на KMEP: **Vidora** — неофициальный Android-клиент,
https://dipodev20.github.io/vidora-app/ (APK на сайте). Исходный код Vidora
закрыт.

## English (v0.5.0)

KMEP 0.5.0 is a pure-Dart YouTube extraction library.

- VISIONOS primary, IOS_PRODUCER fallback and HLS fallback from the same
  VISIONOS response when direct tracks are rejected.
- Parallel client race, Range validation, up to three validated candidates in
  fallback order and all tracks exposed for manual quality selection.
- One cold retry on TIMEOUT without cache; the error is surfaced only after the
  second failure.
- On-device player.js execution and BotGuard PO tokens for configurations that
  need them.
- Typed search, channels, playlists and comments.
- No JVM, no Python runtime, no backend server. GPL-3.0-or-later.

Install from pub.dev (`kmep: ^0.5.0`) or GitHub tag `v0.5.0`.
Repo: https://github.com/dipodev20/kmep

Application on KMEP: **Vidora** — unofficial Android client,
https://dipodev20.github.io/vidora-app/ (APK downloads on the site). Vidora's
source code is closed.
