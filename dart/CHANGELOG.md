# Changelog

All notable changes to the `kmep` Dart package are documented here.
Repository-level history (license, branding, CI): see the
[root CHANGELOG](https://github.com/dipodev20/kmep/blob/main/CHANGELOG.md).

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html)
(pre-1.0: minor versions may carry breaking changes, noted below).

## [Unreleased]

## [0.6.1] — 2026-12-29

Formatting and metadata release (no API changes).

### Fixed

- `dart format` applied to all package sources and tests (7 files:
  `channel_client.dart`, `innertube_client.dart`, `watch_page_meta.dart`,
  `player_parser.dart`, `search_client.dart`, `shorts_test.dart`,
  `stream_bundle_test.dart`).
- Pana static analysis score fixed from 40/50 to 50/50 (package score
  150/160 → 160/160).

### Changed

- Version bumped to `0.6.1` (`RemoteConfig.kmepVersion` default too).
- README updated: GPL-3.0-or-later is explicit and Vidora source code is
  published under GPL-3.0-or-later at
  https://github.com/dipodev20/vidora-app (Flutter app in `app/`).

### По-русски

- Применено `dart format` ко всем исходникам и тестам пакета (7 файлов:
  `channel_client.dart`, `innertube_client.dart`, `watch_page_meta.dart`,
  `player_parser.dart`, `search_client.dart`, `shorts_test.dart`,
  `stream_bundle_test.dart`).
- Static analysis Pana исправлен с 40/50 до 50/50 (оценка пакета
  150/160 → 160/160).
- Версия поднята до `0.6.1` (и значение по умолчанию
  `RemoteConfig.kmepVersion`).
- Обновлён README: явно указана GPL-3.0-or-later и открытый исходный код
  Vidora под GPL-3.0-or-later: https://github.com/dipodev20/vidora-app
  (Flutter-приложение в `app/`). Изменений API нет.


- Multi-site support is explicitly out of scope for the 1.0 horizon.

## [0.6.0] — 2026-12-28

Shorts release: Shorts search/feed/sequence, age skipping and tri-state flags.

### Added

- **Shorts search** — live Shorts-only filter (`kShortsSearchParams = EgIQCQ==`)
  and `shortsLockupViewModel` parsing in regular search results, Shorts feed
  and channel Shorts tab; live `overlayMetadata.secondaryRow.metadataParts`
  views/date parsing; empty pages are returned as empty results, not errors.
- **Shorts feed and swipe sequence** — `Kmep.shortsFeed` pagination and
  `Kmep.shortsSequence` over `/reel/reel_watch_sequence` with cross-page
  deduplication (`seenVideoIds`), variable batch loading without pauses or
  duplicate requests (`minItems`, `maxRequests`), continuation-end empty page
  and clear `rateLimited` errors.
- **Age-restricted Shorts** — `VideoSearchResult.isAgeRestricted` detection
  and skipping in sequences; stream extraction preserves `AGE`; parser avoids
  false `AGE` classification from generic page text.
- **Tri-state flags** — `VideoSearchResult.isShort` is `bool` (`true` for
  Shorts cards). `VideoInfo.isShort` and `StreamBundle.isShortsEligible` are
  now `bool?` (`true` / `false` / `null` = unknown on bot-check or missing
  microformat). `StreamBundle.isFamilySafe` is exposed as `bool?`.
- **Channel Shorts tab** — `kChannelShortsTab` parsing for `shortsLockupViewModel`
  pages, continuation and empty pages.
- Fixtures and tests for RU/US Shorts search, swipe pages, channel tab,
  age-restricted items and bot-check watch pages; updated README/docs in
  English and Russian.

### Changed

- Package version bumped to `0.6.0` (`RemoteConfig.kmepVersion` default too).

### По-русски

- **Поиск Shorts** — живой Shorts-фильтр (`kShortsSearchParams = EgIQCQ==`) и
  разбор `shortsLockupViewModel` в обычном поиске, ленте Shorts и вкладке
  Shorts канала; просмотры/дата из `overlayMetadata.secondaryRow.metadataParts`;
  пустые страницы возвращаются пустым списком, а не ошибкой.
- **Лента и свайп-последовательность Shorts** — пагинация `Kmep.shortsFeed`
  и `Kmep.shortsSequence` поверх `/reel/reel_watch_sequence` со сквозной
  дедупликацией (`seenVideoIds`), плавной загрузкой переменных пачек без
  пауз/дублей (`minItems`, `maxRequests`), пустой страницей в конце
  continuation и понятными ошибками `rateLimited`.
- **Возрастные Shorts** — пометка `VideoSearchResult.isAgeRestricted`, пропуск
  в последовательностях; извлечение потоков сохраняет `AGE`; парсер не даёт
  ложный `AGE` из общего текста страницы.
- **Tri-state флаги** — `VideoSearchResult.isShort` — `bool` (`true` для
  Shorts-карточек). `VideoInfo.isShort` и `StreamBundle.isShortsEligible`
  теперь `bool?` (`true` / `false` / `null` = неизвестно при bot-check или
  отсутствии microformat). `StreamBundle.isFamilySafe` доступен как `bool?`.
- **Вкладка Shorts канала** — разбор `shortsLockupViewModel` через
  `kChannelShortsTab`, continuation и пустые страницы.
- Фикстуры и тесты для RU/US Shorts-поиска, страниц свайпа, вкладки канала,
  возрастных роликов и bot-check watch-страниц; обновлены README/доки на двух
  языках.

### Changed / Изменено

- Версия пакета поднята до `0.6.0` (и значение по умолчанию
  `RemoteConfig.kmepVersion`).


## [0.5.3] — 2026-12-26

Streams and live chat release.

### Added

- **Live chat client** — `LiveChatClient` fetches the live chat continuation,
  polls with YouTube's `timeoutMs` cadence, supports both Top chat and all
  messages (via the popout page continuation), and parses superchat/membership
  priority flags plus emoji runs/images.
- **Live/recorded streams in search** — search results now distinguish live
  broadcasts from recordings and expose live metadata for the Streams section.
- **Live chat tests** — coverage for chat parsing, all-messages continuation,
  timeout cadence, priority flags and search stream classification.

### По-русски

- **Клиент живого чата** — `LiveChatClient` получает continuation чата,
  опрашивает его с интервалом `timeoutMs` от YouTube, поддерживает режимы
  «Интересные» и «Все» (через continuation popout-страницы), а также флаги
  суперчата/участников и эмодзи (серии и изображения).
- **Эфиры в поиске** — результаты поиска теперь отличают прямые эфиры от
  записей и отдают данные для раздела «Эфиры».
- **Тесты живого чата** — разбор чата, continuation «Все», интервал опроса,
  приоритетные сообщения и классификация эфиров в поиске.

## [0.5.2] — 2026-12-25

Age-gate error classification release.

### Fixed

- **Localized age gate** — `PlayerParser` now detects `AGE` from
  `playabilityStatus.desktopLegacyAgeGateReason`, from localized
  `reason`/`subreason`/`errorScreen` text (Russian «Войдите в свой аккаунт»,
  «возраст», «взросл»), and from `This video may be inappropriate for some
  users.` instead of falling back to `unavailable`.
- **Localized bot-check/geo** — Russian bot-check («подтвердить, что вы не
  бот») and geo reasons are classified as `BOT_CHECK` / `GEO`.
- **Terminal error propagation** — when every client fails for an explainable
  reason, `StreamBundleExtractor` now throws `AGE` / `GEO` / `BOT_CHECK`
  instead of generic `NO_STREAMS`.

### Tests

- Added parser tests for localized age/bot/geo reasons and a stream-bundle
  test asserting `AGE` propagation when all clients are age-gated.

### По-русски

- Возрастное ограничение теперь распознаётся по
  `playabilityStatus.desktopLegacyAgeGateReason`, локализованным строкам
  (включая русское «Войдите в свой аккаунт») и формулировке
  `This video may be inappropriate for some users.` — вместо `unavailable`.
- Русские бот-чек и гео-причины классифицируются как `BOT_CHECK` / `GEO`.
- `StreamBundleExtractor` пробрасывает `AGE` / `GEO` / `BOT_CHECK` вместо
  общего `NO_STREAMS`, когда все клиенты упали по понятной причине.
- Добавлены тесты парсера и проброса `AGE`.

## [0.5.1] — 2026-12-24

Search pagination release: continuation tokens are now parsed and returned.

### Added

- **Search continuation** — `SearchClient.search` now parses
  `continuationItemRenderer` tokens and `estimatedResults` from InnerTube
  responses (`parseSearchResultPage`), so callers can load subsequent result
  pages via `SearchResultPage.continuation`.
- Tests for continuation/estimated-results parsing and for passing `hl`, `gl`
  and continuation tokens into InnerTube search requests.

### Fixed

- Search pages no longer lose the next-page token that YouTube already returns.

### Packaging

- `example/example.dart` is now included in the published package.
- Shortened the pubspec description to fit pub.dev limits and formatted the
  Dart sources; fixed an unresolved dartdoc reference.
- `pana` score: 160/160.

### По-русски

- `SearchClient.search` теперь разбирает continuation-токен и `estimatedResults`
  из ответа InnerTube (`parseSearchResultPage`), поэтому доступна подгрузка
  следующих страниц через `SearchResultPage.continuation`.
- Добавлены тесты разбора continuation/estimatedResults и передачи `hl`, `gl`
  и continuation в запросы поиска InnerTube.
- `example/example.dart` теперь входит в публикуемый пакет; описание pubspec
  сокращено под лимит pub.dev, исходники отформатированы, исправлена
  dartdoc-ссылка. Оценка `pana`: 160/160.

## [0.5.0] — 2026-12-23

Stream-bundle release: VISIONOS primary, IOS_PRODUCER fallback, HLS fallback
and validated adaptive/muxed candidates.

### Added

- **Parallel stream-bundle pipeline** — VISIONOS and IOS_PRODUCER are raced
  in parallel; tracks are aggregated and up to three validated muxed/adaptive
  candidates are returned in fallback order.
- **HLS fallback** — when VISIONOS direct tracks are rejected, KMEP tries the
  HLS master from the same VISIONOS response, then IOS_PRODUCER, then retries
  VISIONOS with rotated visitorData.
- **Full track exposure** — muxed, video-only and audio-only candidates are
  exposed for manual quality selection.

### Fixed

- **Range validation** — open `Range: bytes=0-` and 1 MiB tail probes reject
  streams that fail validation or return HTTP 403/HTML.
- **VISIONOS 403/bot-check** — visitorData/session rotation and retry instead
  of returning stale links.
- **TIMEOUT handling** — one cold retry without cached bundle, metadata,
  PO-token or player.js state; all-client timeouts are classified as TIMEOUT
  so the retry runs, and the error is surfaced only after the second failure.
- Metadata/avatar/thumbnail robustness and stricter HTTP(S) URL filtering.

### По-русски

- Основной клиент — VISIONOS, запасной — IOS_PRODUCER, при отклонении прямых
  потоков — HLS-фолбэк из ответа VISIONOS, затем IOS_PRODUCER и повтор VISIONOS.
- Возвращаются до трёх проверенных кандидатов в порядке фолбэка; все дорожки
  доступны для ручного выбора качества.
- Один холодный повтор при TIMEOUT без кэша; ошибка только после второй неудачи.
- Устаревшие клиентские конфигурации не входят в основной порядок приоритета.

## [0.3.1] — 2026-12-20

Bugfix release: avatar robustness and stream-selection hardening. No API changes.

### Fixed

- Channel avatars and comment author avatars are normalized across current and
  legacy YouTube response shapes.
- Safer stream candidate filtering, URL validation and visitor-data parity.

## [0.3.0] — 2026-09-10

### Added

- Channels, videos tabs and playlists with pagination.
- Comments with top/newest sorting, replies, pinned/hearted/verified flags.
- `Kmep` facade methods for channel, playlist and comment APIs.
- New models, fixtures and unit tests.
- `llms.txt` and diagnostic tools.

### Changed

- Package renamed from `kmep_proto` to `kmep`.
- License switched to GPL-3.0-or-later.

## [0.2.0] — 2026-09-09

### Added

- Public `Kmep` facade, typed search/shorts, `CachedWatchPageMetaProvider`,
  on-device BotGuard PO token support and pluggable JS runtimes.
- `NodeProcessJsRuntime` for CLI/server targets.

## [0.1.0] — 2026-08-22

Initial prototype: InnerTube client logic, `player.js` resolution, on-device
PO tokens, extraction cache and diagnostic harness.

[Unreleased]: https://github.com/dipodev20/kmep/compare/v0.6.1...HEAD
[0.6.1]: https://github.com/dipodev20/kmep/compare/v0.6.0...v0.6.1
[0.6.0]: https://github.com/dipodev20/kmep/compare/v0.5.3...v0.6.0
[0.5.3]: https://github.com/dipodev20/kmep/compare/v0.5.2...v0.5.3
[0.5.2]: https://github.com/dipodev20/kmep/compare/v0.5.1...v0.5.2
[0.5.1]: https://github.com/dipodev20/kmep/compare/v0.5.0...v0.5.1
[0.5.0]: https://github.com/dipodev20/kmep/compare/v0.4.3...v0.5.0
[0.3.1]: https://github.com/dipodev20/kmep/compare/v0.3.0...v0.3.1
[0.3.0]: https://github.com/dipodev20/kmep/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/dipodev20/kmep/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/dipodev20/kmep/releases/tag/v0.1.0
