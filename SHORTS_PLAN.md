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

- [ ] Добавить обрезанные реальные фикстуры:
  - поиск Shorts RU и US;
  - свайп-лента (первая и вторая страницы, с prefetch и без);
  - вкладка Shorts канала;
  - watch-страница Shorts с `isShortsEligible`/`isFamilySafe`;
  - возрастное ограничение (playerResponse `LOGIN_REQUIRED`/age и
    prefetch с `isFamilySafe=false`).
- [ ] Зафиксировать происхождение фикстур в тестах/доке.

## Этап 2. KMEP: лента и поиск Shorts

- [ ] Заменить фильтр Shorts на живой `EgIQCQ==`.
- [ ] Разбирать `shortsLockupViewModel` в поиске и в Shorts-ленте
  (`isShort=true`, превью, continuation).
- [ ] Пустые страницы Shorts возвращать как пустой список без ошибки.
- [ ] Чинить просмотры/дату из `overlayMetadata.secondaryRow.metadataParts`
  (и старый `secondaryText` как fallback).
- [ ] Добавить `shortsSequence` поверх `/reel/reel_watch_sequence`:
  continuation, дедупликация внутри и между страницами, обогащение из
  prefetch (`videoDetails`/`microformat`).
- [ ] Поддержать `isShortsEligible` (watch meta, ответ player/metadata,
  `VideoInfo`).
- [ ] Починить вкладку Shorts канала (`shortsLockupViewModel`,
  continuation, пустая страница без ошибки).
- [ ] Возрастные ограничения: помечать `isAgeRestricted`, пропускать
  такие записи в последовательности; для потока сохранять
  `KMEPErrorCode.age`.
- [ ] Юнит-тесты на фикстурах + live-проверка RU/US; посчитать реальное
  число Shorts за 5 страниц; зафиксировать результаты.
- [ ] Коммит после каждого пункта; тег не выпускать.

## Что не проверено на живых данных

- Реальная возрастно-ограниченная Shorts-запись в выдаче (проверка
  только по фикстуре/существующему классификатору `AGE`).
- Поведение при исчерпании continuation и на очень быстрых сериях
  запросов (rate-limit/бот-чек).
- Персональная лента Shorts без cookies/авторизации.
