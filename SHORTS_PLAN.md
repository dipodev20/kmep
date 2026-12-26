# Shorts plan — stages 1–2 (KMEP only)

Scope: only the KMEP repository, branch `feature/shorts` from `main`.
Vidora, `main` and release tags are not touched in this stage.

Проверенная живая база (2026-12-26, WEB-клиент без авторизации):
- поиск Shorts: `/search` с фильтром чипа Shorts `EgIQCQ==` отдаёт
  `shortsLockupViewModel` (25 шт./стр.) и continuation;
- свайп-лента: `/reel/reel_watch_sequence` (seed `videoId` -> 1 запись,
  continuation -> 8–10 записей), встречаются дубли;
- обычный поиск содержит полки `shortsLockupViewModel`, которые KMEP
  раньше не разбирал;
- `reelWatchEndpoint` может нести
  `unserializedPrefetchData.playerResponse` с `isShortsEligible`,
  `isFamilySafe`, `playabilityStatus`;
- текущий `kShortsSearchParams = 8gEBGgIgAQ==` устарел и даёт обычный
  поиск, а не Shorts-only;
- `overlayMetadata` живого lockup использует `secondRow.metadataParts`
  вместо `secondaryText`, поэтому просмотры были 0;
- вкладка Shorts канала отдаёт `shortsLockupViewModel`, но парсер
  канала её не читает;
- пустая валидная выдача Shorts должна возвращаться пустой страницей,
  а не ошибкой `parseError`;
- возрастные/непроигрываемые ролики нужно помечать и пропускать.

## Этап 1. Фикстуры (живые срезы)

- [x] Добавить обрезанные реальные фикстуры:
  - поиск Shorts RU и US;
  - свайп-лента (первая и вторая страницы, с prefetch и без);
  - вкладка Shorts канала;
  - watch-страница Shorts с `isShortsEligible`/`isFamilySafe`;
  - возрастное ограничение (playerResponse `LOGIN_REQUIRED`/age и
    prefetch с `isFamilySafe=false`).
- [x] Зафиксировать происхождение фикстур в тестах/доке.

## Этап 2. KMEP: лента и поиск Shorts

- [x] Заменить фильтр Shorts на живой `EgIQCQ==`.
- [x] Разбирать `shortsLockupViewModel` в поиске и в Shorts-ленте
  (`isShort=true`, превью, continuation).
- [x] Пустые страницы Shorts возвращать как пустой список без ошибки.
- [x] Чинить просмотры/дату из `overlayMetadata.secondaryRow.metadataParts`
  (и старый `secondaryText` как fallback).
- [x] Добавить `shortsSequence` поверх `/reel/reel_watch_sequence`:
  continuation, дедупликация внутри и между страницами, обогащение из
  prefetch (`videoDetails`/`microformat`).
- [x] Поддержать `isShortsEligible` (watch meta, ответ player/metadata,
  `VideoInfo`).
- [x] Починить вкладку Shorts канала (`shortsLockupViewModel`,
  continuation, пустая страница без ошибки).
- [x] Возрастные ограничения: помечать `isAgeRestricted`, пропускать
  такие записи в последовательности; для потока сохранять
  `KMEPErrorCode.age`.
- [x] Юнит-тесты на фикстурах + live-проверка RU/US; посчитать реальное
  число Shorts за 5 страниц; зафиксировать результаты.
- [x] Коммит после каждого пункта; тег не выпускать.

## Результаты live-проверки (2026-12-26, без авторизации)

Поиск Shorts (5 страниц, continuation подставлялся; raw = сколько
пришло в ответе, new = сколько новых ID после дедупликации):

| Локаль/запрос | raw по страницам | новых по страницам | уникальных за 5 стр. |
|---|---|---|---|
| ru/RU «музыка» | 25,25,25,25,25 | 25,14,20,12,14 | 85 |
| en/US «music» | 25,25,25,25,25 | 25,16,13,15,22 | 91 |

Свайп-лента `reel_watch_sequence` (seed из первого Short поиска, 5 страниц,
дедупликация через `seenVideoIds`):

| Локаль | новых по страницам | уникальных за 5 стр. |
|---|---|---|
| ru/RU | 1,8,8,8,7 | 32 |
| en/US | 1,8,7,7,6 | 29 |

Вкладка Shorts канала `UCG0jGW2lTJgeLNJsO_4_axA`: RU и US — по 48 Shorts
на первой странице, continuation есть, все `isShort=true`.

Просмотры/даты: RU первый Short — 27000 просмотров, «18 ч назад»;
US первый — 22000000, «1mo ago».

Потоки: 2/2 Shorts получили потоки (VISIONOS, 3 кандидата) за ~4.8–4.9 с,
`isAgeRestricted=false`. `isShortsEligible` через watch-мету в этом
прогоне был null: YouTube отдал watch-страницу с bot-check вместо
`ytInitialPlayerResponse` с microformat (на живой watch-странице
YVNSdsZ2xKU ранее было `isShortsEligible=true`, `isFamilySafe=true`;
это зафиксировано в `watch_short.html`).

## Что не проверено на живых данных

- Реальная возрастно-ограниченная Shorts-запись в живой выдаче не
  найдена: пропуск проверен юнит-тестами на фикстуре
  (`isFamilySafe=false` + `LOGIN_REQUIRED`/age), а не на живом ролике.
- `isShortsEligible` на живом потоке не подтверждён через KMEP: watch
  fetch в прогоне получил bot-check страницу без `ytInitialPlayerResponse`;
  парсер проверен на живой watch-странице из фикстуры. Для VISIONOS
  `/player` microformat не отдаёт.
- Исчерпание continuation не достигнуто (на всех 5 страницах continuation
  ещё был); rate-limit при быстрых сериях запросов не воспроизводился.
- Персональная лента Shorts без cookies/авторизации недоступна;
  `reel_watch_sequence` даёт связанную последовательность и на разных
  прогонах/страницах размер пачки менялся (1 или 8–10).
- `shortsSequence` без переданного `seenVideoIds` не помнит дубли между
  отдельными вызовами (кэшируется по continuation); сквозная
  дедупликация требует общего Set, что и задокументировано в API.
