// KMEP — a from-scratch YouTube extraction library for Dart.
// Copyright (C) 2026 dipodev20
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License
// along with this program.  If not, see <https://www.gnu.org/licenses/>.

import 'package:http/http.dart' as http;

import '../clients/client_configs.dart';
import '../clients/innertube_client.dart';
import '../core/avatar_url.dart';
import '../parsers/player_parser.dart';
import '../models/kmep_models.dart';

/// A page of the shorts feed: items plus an opaque continuation token
/// (`null` means there are no more pages).
class ShortsFeedPage {
  final List<VideoSearchResult> items;
  final String? continuation;
  const ShortsFeedPage({required this.items, this.continuation});
}

/// One page of the swipe Shorts sequence (`/reel/reel_watch_sequence`):
/// items plus an opaque continuation token (`null` at the end).
class ShortsSequencePage {
  final List<VideoSearchResult> items;
  final String? continuation;
  const ShortsSequencePage({required this.items, this.continuation});
}

/// InnerTube search filter (protobuf, base64) that returns only Shorts —
/// the same one YouTube's own "Shorts" search chip sends. Живая проверка
/// 2026-12-26: старый 8gEBGgIgAQ== давал обычный поиск с полками Shorts.
const String kShortsSearchParams = 'EgIQCQ==';

/// InnerTube search filter that YouTube's "Live now" chip sends. Returns
/// only currently running broadcasts.
const String kLiveSearchParams = 'EgJAAQ%3D%3D';

/// Search and shorts-feed extraction. Does not need a [JsRuntime] or a
/// PO token provider — YouTube's `/search` endpoint is far more tolerant
/// than `/player` and works reliably on the WEB client alone.
///
/// Usually you get one of these from [Kmep.search], but it can be used
/// standalone if you only need search (e.g. a lightweight autocomplete
/// feature) without paying for the rest of the extraction stack.
class SearchClient {
  final InnerTubeClient _client;

  SearchClient({String hl = 'en', String gl = 'US', http.Client? httpClient})
      : _hl = hl,
        _gl = gl,
        _client = InnerTubeClient(
          ClientRegistry.resolved('WEB'),
          httpClient: httpClient,
        );

  final String _hl;
  final String _gl;

  /// Regular YouTube search. [continuation] paginates a previous result.
  /// [params] is an optional InnerTube filter (e.g. [kLiveSearchParams]).
  Future<SearchResultPage> search(
    String query, {
    String? continuation,
    String? params,
  }) async {
    final resp = await _client.fetchSearch(
      query,
      continuation: continuation,
      params: params,
      hl: _hl,
      gl: _gl,
    );
    return parseSearchResultPage(resp);
  }

  /// One page of a Shorts-only feed for [query]. Pass the previous
  /// page's [continuation] to fetch the next page.
  Future<ShortsFeedPage> shortsFeed({
    required String query,
    String? continuation,
  }) async {
    final resp = await _client.fetchSearch(
      query,
      continuation: continuation,
      params: continuation == null ? kShortsSearchParams : null,
      hl: _hl,
      gl: _gl,
    );
    final items = <VideoSearchResult>[];
    final seenIds = <String>{};
    String? nextToken;

    void walk(dynamic node) {
      if (node is Map) {
        final lockup = node['shortsLockupViewModel'];
        if (lockup is Map) {
          final item = parseShortsLockup(lockup.cast<String, dynamic>());
          if (item != null && seenIds.add(item.videoId)) items.add(item);
        }
        if (node['continuationItemRenderer'] is Map) {
          final ce =
              (node['continuationItemRenderer'] as Map)['continuationEndpoint'];
          if (ce is Map && ce['continuationCommand'] is Map) {
            final t = ce['continuationCommand']['token'];
            if (t is String && t.isNotEmpty) nextToken = t;
          }
        }
        node.values.forEach(walk);
      } else if (node is List) {
        for (final v in node) {
          walk(v);
        }
      }
    }

    walk(resp);
    // Валидная страница может не содержать Shorts (регион/язык/запрос) —
    // это пустая страница, а не ошибка парсинга.
    return ShortsFeedPage(items: items, continuation: nextToken);
  }

  /// One batch of the shorts swipe sequence: seed by [videoId], then pass
  /// [continuation]. Pass the same [seenVideoIds] set across calls to
  /// filter duplicates returned by YouTube.
  ///
  /// YouTube returns variable batches (1 item or 8–10). To load without
  /// pauses/empty pages, this method automatically requests the next
  /// continuation when a page yields only duplicates/age-skipped/empty
  /// items, and keeps requesting until at least [minItems] fresh items are
  /// collected or continuation ends. [maxRequests] bounds the work per
  /// call; if reached, the returned continuation can be used for the next
  /// call.
  Future<ShortsSequencePage> shortsSequence({
    String? videoId,
    String? continuation,
    Set<String>? seenVideoIds,
    int minItems = 1,
    int maxRequests = 4,
  }) async {
    if ((videoId == null || videoId.isEmpty) &&
        (continuation == null || continuation.isEmpty)) {
      throw ArgumentError('shortsSequence needs videoId or continuation');
    }
    if (minItems < 1) {
      throw ArgumentError.value(minItems, 'minItems', 'must be >= 1');
    }
    if (maxRequests < 1) {
      throw ArgumentError.value(maxRequests, 'maxRequests', 'must be >= 1');
    }
    final seen = seenVideoIds ?? <String>{};
    final items = <VideoSearchResult>[];
    final seed = videoId;
    var next = continuation;
    for (var request = 0; request < maxRequests; request++) {
      final resp = await _client.fetchReelWatchSequence(
        videoId: request == 0 ? seed : null,
        continuation: next,
        hl: _hl,
        gl: _gl,
      );
      final page = parseShortsSequence(resp, seenVideoIds: seen);
      items.addAll(page.items);
      next = page.continuation;
      if (items.length >= minItems || next == null) break;
    }
    return ShortsSequencePage(items: items, continuation: next);
  }

  void close() => _client.close();
}

/// `shortsLockupViewModel` -> [VideoSearchResult]. There's no channel name
/// on this renderer (it's not sent for shorts-shelf lockups).
VideoSearchResult? parseShortsLockup(Map<String, dynamic> lockup) {
  String? videoId;
  try {
    final cmd = lockup['onTap']?['innertubeCommand'] as Map?;
    final reel = cmd?['reelWatchEndpoint'] as Map?;
    videoId = reel?['videoId']?.toString();
  } catch (_) {}
  if (videoId == null || videoId.isEmpty) return null;

  var title = '';
  var views = '';
  var date = '';
  try {
    final om = lockup['overlayMetadata'] as Map?;
    title = om?['primaryText']?['content']?.toString() ?? '';
    // Живой формат 2026: overlayMetadata.secondaryRow.metadataParts[].text.
    // Старый secondaryText оставляем как fallback.
    final parts = <String>[];
    final legacy = om?['secondaryText']?['content']?.toString();
    if (legacy != null && legacy.isNotEmpty) parts.add(legacy);
    final metadataParts = om?['secondRow']?['metadataParts'];
    if (metadataParts is List) {
      for (final p in metadataParts) {
        final text = (p as Map?)?['text']?['content']?.toString() ?? '';
        if (text.isNotEmpty) parts.add(text);
      }
    }
    for (final part in parts) {
      for (final segment in part.split(RegExp(r'[·•]'))) {
        final text = segment.trim();
        if (text.isEmpty) continue;
        final lower = text.toLowerCase();
        final looksLikeViews = lower.contains('view') ||
            lower.contains('просмотр') ||
            lower.contains('зрител');
        if (looksLikeViews && views.isEmpty) {
          views = text;
        } else if (!looksLikeViews && date.isEmpty) {
          date = text;
        }
      }
    }
  } catch (_) {}

  var thumb = '';
  try {
    final sources = (lockup['thumbnailViewModel'] as Map)['thumbnailViewModel']
        ['image']['sources'] as List;
    if (sources.isNotEmpty && sources.last is Map) {
      thumb = (sources.last as Map)['url']?.toString() ?? '';
    }
  } catch (_) {}

  return VideoSearchResult(
    videoId: videoId,
    title: title,
    channelName: '',
    durationSeconds: 0,
    viewCount: views.isNotEmpty ? viewsFromText(views) : 0,
    thumbnailUrl: normalizeHttpUrl(thumb),
    uploadDate: date,
    isShort: true,
    isAgeRestricted: lockup['isAgeRestricted'] == true,
  );
}

/// Parses one `/reel/reel_watch_sequence` response. Deduplicates by
/// videoId within the page and against [seenVideoIds] (the set is updated
/// in place so the caller can reuse it for the next continuation).
ShortsSequencePage parseShortsSequence(
  Map<String, dynamic> response, {
  Set<String>? seenVideoIds,
}) {
  final seen = seenVideoIds ?? <String>{};
  final items = <VideoSearchResult>[];

  final entries = response['entries'];
  if (entries is List) {
    for (final entry in entries) {
      if (entry is! Map) continue;
      final rw = _findReelWatchEndpoint(entry);
      if (rw == null) continue;
      final item = _shortsItemFromReelEndpoint(rw);
      if (item == null) continue;
      if (!seen.add(item.videoId)) continue;
      // Возрастные/взрослые ролики пропускаем в ленте.
      if (item.isAgeRestricted) continue;
      items.add(item);
    }
  }

  String? next;
  final ce =
      response['continuationEndpoint']?['continuationCommand']?['token'];
  if (ce is String && ce.isNotEmpty) next = ce;

  return ShortsSequencePage(items: items, continuation: next);
}

Map<String, dynamic>? _findReelWatchEndpoint(dynamic node, [int depth = 0]) {
  if (depth > 8 || node == null) return null;
  if (node is Map) {
    final direct = node['reelWatchEndpoint'];
    if (direct is Map && direct['videoId'] is String &&
        (direct['videoId'] as String).isNotEmpty) {
      return direct.cast<String, dynamic>();
    }
    for (final v in node.values) {
      final found = _findReelWatchEndpoint(v, depth + 1);
      if (found != null) return found;
    }
  } else if (node is List) {
    for (final v in node) {
      final found = _findReelWatchEndpoint(v, depth + 1);
      if (found != null) return found;
    }
  }
  return null;
}

VideoSearchResult? _shortsItemFromReelEndpoint(Map<String, dynamic> rw) {
  final id = rw['videoId']?.toString() ?? '';
  if (id.isEmpty) return null;

  var title = '';
  var channel = '';
  var duration = 0;
  var views = 0;
  var date = '';
  var ageRestricted = false;
  final prefetch = rw['unserializedPrefetchData']?['playerResponse'];
  if (prefetch is Map) {
    final prefetchMap = prefetch.cast<String, dynamic>();
    ageRestricted = PlayerParser.isAgeRestrictedResponse(prefetchMap);
    final vd = prefetch['videoDetails'];
    final mf = prefetch['microformat']?['playerMicroformatRenderer'];
    if (vd is Map) {
      title = vd['title']?.toString() ?? '';
      channel = vd['author']?.toString() ?? '';
      duration =
          int.tryParse(vd['lengthSeconds']?.toString() ?? '') ?? 0;
      views = int.tryParse(vd['viewCount']?.toString() ?? '') ?? 0;
    }
    if (mf is Map) {
      if (title.isEmpty) title = mf['title']?.toString() ?? '';
      if (channel.isEmpty) channel = mf['ownerChannelName']?.toString() ?? '';
      if (duration == 0) {
        duration = int.tryParse(mf['lengthSeconds']?.toString() ?? '') ?? 0;
      }
      if (views == 0) {
        views = int.tryParse(mf['viewCount']?.toString() ?? '') ?? 0;
      }
      date = mf['publishDate']?.toString() ??
          mf['uploadDate']?.toString() ??
          '';
      if (mf['isFamilySafe'] == false) ageRestricted = true;
    }
  }

  var thumb = '';
  final thumbs = rw['thumbnail']?['thumbnails'];
  if (thumbs is List && thumbs.isNotEmpty && thumbs.last is Map) {
    thumb = (thumbs.last as Map)['url']?.toString() ?? '';
  }
  if (thumb.isEmpty) {
    final vd = prefetch is Map ? prefetch['videoDetails'] : null;
    final list = vd is Map ? (vd['thumbnail']?['thumbnails']) : null;
    if (list is List && list.isNotEmpty && list.last is Map) {
      thumb = (list.last as Map)['url']?.toString() ?? '';
    }
  }

  return VideoSearchResult(
    videoId: id,
    title: title,
    channelName: channel,
    durationSeconds: duration,
    viewCount: views,
    thumbnailUrl: normalizeHttpUrl(thumb),
    uploadDate: date,
    isShort: true,
    isAgeRestricted: ageRestricted,
  );
}

/// Parses one page of an InnerTube `/search` response: video renderers
/// (deduplicated by video ID, capped at 40 per page), the continuation
/// token for the next page (`null` when there are no more pages), and
/// YouTube's estimated total result count when present.
SearchResultPage parseSearchResultPage(Map<String, dynamic> response) {
  final items = <VideoSearchResult>[];
  final seenIds = <String>{};
  String? nextToken;

  void walk(dynamic node) {
    if (node is Map) {
      for (final key in const [
        'videoRenderer',
        'gridVideoRenderer',
        'reelItemRenderer',
      ]) {
        final r = node[key];
        if (r is Map) {
          final item = _rendererToItem(r.cast<String, dynamic>(),
              isShort: key == 'reelItemRenderer');
          if (item != null && seenIds.add(item.videoId)) items.add(item);
        }
      }
      final shortsLockup = node['shortsLockupViewModel'];
      if (shortsLockup is Map) {
        final item =
            parseShortsLockup(shortsLockup.cast<String, dynamic>());
        if (item != null && seenIds.add(item.videoId)) items.add(item);
      }
      final continuation = node['continuationItemRenderer'];
      if (continuation is Map) {
        final endpoint = continuation['continuationEndpoint'];
        if (endpoint is Map && endpoint['continuationCommand'] is Map) {
          final token = (endpoint['continuationCommand'] as Map)['token'];
          if (token is String && token.isNotEmpty) nextToken = token;
        }
      }
      for (final v in node.values) {
        walk(v);
      }
    } else if (node is List) {
      for (final v in node) {
        walk(v);
      }
    }
  }

  walk(response);
  final estimatedRaw = response['estimatedResults'];
  final estimated = estimatedRaw is num
      ? estimatedRaw.toInt()
      : int.tryParse('${estimatedRaw ?? ''}');
  return SearchResultPage(
    results: items.take(40).toList(),
    continuation: nextToken,
    estimatedResults: estimated,
  );
}

/// Recursively walks an InnerTube `/search` response and collects
/// `videoRenderer` / `gridVideoRenderer` / `reelItemRenderer` nodes,
/// deduplicated by video ID. Capped at 40 results per page (matches
/// what YouTube's own search page renders per batch).
List<VideoSearchResult> parseSearchResults(Map<String, dynamic> response) =>
    parseSearchResultPage(response).results;

/// Parses a watch-next (/next by videoId) response or a related-videos
/// continuation page into lightweight video cards + the next continuation.
SearchResultPage parseRelatedVideos(Map<String, dynamic> response) {
  final items = <VideoSearchResult>[];
  final seenIds = <String>{};
  String? nextToken;

  Map<String, dynamic>? secondaryRoot;
  void findSecondary(dynamic node, int depth) {
    if (secondaryRoot != null || depth > 16 || node == null) return;
    if (node is Map) {
      final sec = node['secondaryResults'];
      if (sec is Map) {
        secondaryRoot = sec.cast<String, dynamic>();
        return;
      }
      for (final v in node.values) {
        findSecondary(v, depth + 1);
      }
    } else if (node is List) {
      for (final v in node) {
        findSecondary(v, depth + 1);
      }
    }
  }

  findSecondary(response, 0);
  final root = secondaryRoot ?? response;

  void walk(dynamic node, int depth) {
    if (depth > 20 || node == null) return;
    if (node is Map) {
      for (final key in const [
        'videoRenderer',
        'compactVideoRenderer',
        'gridVideoRenderer',
        'reelItemRenderer',
      ]) {
        final r = node[key];
        if (r is Map) {
          final item = _rendererToItem(r.cast<String, dynamic>(),
              isShort: key == 'reelItemRenderer');
          if (item != null && seenIds.add(item.videoId)) items.add(item);
        }
      }
      final lockup = node['lockupViewModel'];
      if (lockup is Map && lockup['contentId'] is String) {
        final item = _lockupToRelatedItem(lockup.cast<String, dynamic>());
        if (item != null && seenIds.add(item.videoId)) items.add(item);
      }
      final cont = node['continuationItemRenderer'];
      if (cont is Map) {
        final ce = cont['continuationEndpoint'];
        if (ce is Map && ce['continuationCommand'] is Map) {
          final t = ce['continuationCommand']['token'];
          if (t is String && t.isNotEmpty) nextToken = t;
        }
      }
      for (final v in node.values) {
        walk(v, depth + 1);
      }
    } else if (node is List) {
      for (final v in node) {
        walk(v, depth + 1);
      }
    }
  }

  walk(root, 0);
  return SearchResultPage(
    results: items.take(40).toList(),
    continuation: nextToken,
  );
}

VideoSearchResult? _lockupToRelatedItem(Map<String, dynamic> lockup) {
  final id = lockup['contentId']?.toString();
  if (id == null || id.isEmpty) return null;
  final meta = lockup['metadata']?['lockupMetadataViewModel'];
  final title =
      (meta?['title']?['content'] ?? meta?['title']?['simpleText'] ?? '')
          .toString();
  var channel = '';
  final rows = meta?['metadata']?['contentMetadataViewModel']?['metadataRows'];
  if (rows is List) {
    for (final row in rows) {
      final parts = (row as Map)['metadataParts'];
      if (parts is! List) continue;
      for (final p in parts) {
        final t = (p as Map)['text']?['content']?.toString() ?? '';
        if (t.isNotEmpty && !t.contains('view') && !t.contains('ago')) {
          channel = t;
          break;
        }
      }
      if (channel.isNotEmpty) break;
    }
  }
  var thumb = '';
  final srcs =
      lockup['contentImage']?['thumbnailViewModel']?['image']?['sources'];
  if (srcs is List && srcs.isNotEmpty && srcs.last is Map) {
    thumb = (srcs.last as Map)['url']?.toString() ?? '';
  }
  return VideoSearchResult(
    videoId: id,
    title: title,
    channelName: channel,
    durationSeconds: 0,
    viewCount: 0,
    thumbnailUrl: normalizeHttpUrl(thumb),
    uploadDate: '',
  );
}

VideoSearchResult? _rendererToItem(Map<String, dynamic> r,
    {bool isShort = false}) {
  final id = r['videoId']?.toString();
  if (id == null || id.isEmpty) return null;

  final title = runsText(r['title']) ?? runsText(r['headline']) ?? '';
  final channelName = runsText(r['ownerText']) ??
      runsText(r['longBylineText']) ??
      runsText(r['shortBylineText']) ??
      '';
  final lengthText = runsText(r['lengthText']);
  final durationSeconds = lengthText != null ? lengthToSeconds(lengthText) : 0;
  final viewCountText =
      runsText(r['viewCountText']) ?? runsText(r['shortViewCountText']);
  final viewCount = viewCountText != null ? viewsFromText(viewCountText) : 0;
  final publishedText = runsText(r['publishedTimeText']) ?? '';
  final isLive = _isLiveRenderer(r);
  final isStreamRecording = !isLive && _isStreamRecordingText(publishedText);
  final liveViewerCount =
      isLive && viewCountText != null ? parseCountFromText(viewCountText) : 0;

  return VideoSearchResult(
    videoId: id,
    title: title,
    channelName: channelName,
    channelAvatar: channelAvatarFromRenderer(r),
    durationSeconds: durationSeconds,
    viewCount: viewCount,
    thumbnailUrl: thumbnailUrlOf(r),
    uploadDate: publishedText,
    isShort: isShort,
    isLive: isLive,
    isStreamRecording: isStreamRecording,
    liveViewerCount: liveViewerCount,
  );
}

/// Detects an active broadcast purely from YouTube metadata badges/live
/// overlay style, never from the title.
bool _isLiveRenderer(Map<String, dynamic> r) {
  final badges = r['badges'];
  if (badges is List) {
    for (final b in badges) {
      if (b is! Map) continue;
      final m = b['metadataBadgeRenderer'];
      if (m is! Map) continue;
      final style = m['style']?.toString() ?? '';
      final icon = m['icon'];
      final iconType = icon is Map ? icon['iconType']?.toString() : null;
      if (style == 'BADGE_STYLE_TYPE_LIVE_NOW' || iconType == 'LIVE') {
        return true;
      }
    }
  }
  final overlays = r['thumbnailOverlays'];
  if (overlays is List) {
    for (final o in overlays) {
      if (o is! Map) continue;
      final ts = o['thumbnailOverlayTimeStatusRenderer'];
      if (ts is Map && ts['style']?.toString() == 'LIVE') return true;
    }
  }
  return false;
}

/// YouTube localizes this marker; the app ships ru/en, but accept the
/// common English/Russian shapes so filtering never relies on the title.
bool _isStreamRecordingText(String text) {
  final t = text.toLowerCase();
  if (t.isEmpty) return false;
  return t.contains('трансляция закончилась') ||
      t.contains('трансляция завершилась') ||
      t.contains('streamed ') ||
      t.startsWith('streamed');
}

/// Parses localized counts like `"1 234"`, `"4,7 тыс."`, `"1.2M views"`,
/// `"765 зрителей"`. Returns exact count when no multiplier is present.
int parseCountFromText(String text) {
  final cleaned = text.replaceAll('\u00a0', ' ').trim();
  final m = RegExp(
    r'([0-9]+(?:[\.,][0-9]+)?)\s*(млрд|млн|тыс\w*|thousand|million|billion|[kmb])?',
    caseSensitive: false,
  ).firstMatch(cleaned);
  if (m == null) return 0;
  final suffix = (m.group(2) ?? '').toLowerCase();
  double mult = 1;
  if (suffix == 'млрд' || suffix == 'billion' || suffix == 'b') {
    mult = 1000000000;
  } else if (suffix == 'млн' || suffix == 'million' || suffix == 'm') {
    mult = 1000000;
  } else if (suffix.startsWith('тыс') ||
      suffix == 'thousand' ||
      suffix == 'k') {
    mult = 1000;
  }
  if (mult == 1) {
    // No multiplier: keep all digits ("4,321 views" -> 4321).
    final digits = cleaned.replaceAll(RegExp('[^0-9]'), '');
    if (digits.isEmpty) return 0;
    return int.tryParse(digits) ?? 0;
  }
  final numberText = m.group(1)!.replaceAll(',', '.');
  final value = double.tryParse(numberText) ?? 0;
  return (value * mult).round();
}

/// Reads InnerTube's `{simpleText}` / `{runs:[{text}]}` text shape.
/// Exposed because it's generically useful when writing your own
/// parsers against renderers this library doesn't cover yet (channels,
/// comments, playlists).
String? runsText(dynamic obj) {
  if (obj is! Map) return null;
  final simple = obj['simpleText'];
  if (simple is String) return simple;
  final runs = obj['runs'];
  if (runs is List && runs.isNotEmpty && runs.first is Map) {
    final text = (runs.first as Map)['text'];
    if (text != null) return text.toString();
  }
  return null;
}

/// Parses a duration string like `"12:34"` or `"1:02:03"` into seconds.
int lengthToSeconds(String text) {
  final parts = text.split(':');
  if (parts.length > 3) return 0;
  var seconds = 0;
  for (final p in parts) {
    seconds = seconds * 60 + (int.tryParse(p.trim()) ?? 0);
  }
  return seconds;
}

/// Parses a localized view-count string (e.g. `"1.2M views"`) by
/// stripping everything but digits. Good enough for sorting/display;
/// not locale-aware beyond that.
int viewsFromText(String text) => parseCountFromText(text);

/// Picks the highest-resolution thumbnail URL out of an InnerTube
/// `thumbnail.thumbnails[]` array, normalizing protocol-relative URLs.
String thumbnailUrlOf(Map<String, dynamic> renderer) {
  final thumb = renderer['thumbnail'];
  if (thumb is Map && thumb['thumbnails'] is List) {
    final list = thumb['thumbnails'] as List;
    if (list.isNotEmpty && list.last is Map) {
      final url = (list.last as Map)['url']?.toString() ?? '';
      return normalizeHttpUrl(url);
    }
  }
  return '';
}
