# Идеи и заметки / Ideas and notes

## Русский

- **Не хардкодить nsig/cipher** — выполнять весь `player.js` в JS-движке через
  browser-shim; это дешевле и устойчивее, чем вырезать отдельные функции.
- **Потоковый пайплайн вместо одного клиента** — VISIONOS (основной),
  IOS_PRODUCER (запасной) и HLS-фолбэк из ответа VISIONOS; альтернативные
  конфигурации InnerTube — только через явные `RemoteConfig` overrides.
- **Range-валидация** — проверять `bytes=0-` и хвост, чтобы не отдавать
  потоки, умирающие после первого мегабайта.
- **Один холодный повтор при TIMEOUT** — сбрасывать кэш bundle/метаданных/
  PO-токена/`player.js`; ошибку показывать только после второй неудачи.
- **Backend** — необязательный прототип yt-dlp-фолбэка, библиотекой не
  используется; не считать его частью основного пайплайна.
- **Кэш и коды ошибок** — типизированные ошибки и LRU/TTL-кэш упрощают
  тестирование и диагностику.

## English

- **Do not hardcode nsig/cipher transforms** — execute the whole `player.js`
  in a JS runtime behind a browser shim.
- **Stream-bundle pipeline** — VISIONOS primary, IOS_PRODUCER fallback and HLS
  fallback from the same VISIONOS response; other InnerTube configs only via
  explicit `RemoteConfig` overrides.
- **Range validation** — probe `bytes=0-` and a tail range to reject streams
  that die after the first megabyte.
- **One cold TIMEOUT retry** — clear bundle/metadata/PO-token/player.js cache;
  surface the error only after the second failure.
- **Backend** — optional yt-dlp fallback prototype, unused by the library.
- **Cache and typed errors** — keep extraction testable and diagnosable.
