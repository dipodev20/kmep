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

import 'dart:convert' show jsonDecode;

/// Нормализует и валидирует URL картинки/аватара. Возвращает пустую
/// строку для пустых, относительных и не-HTTP(S) ссылок — вызывающий код
/// должен трактовать '' как «аватара нет» и показать безопасный fallback.
String normalizeHttpUrl(dynamic raw) {
  if (raw is! String) return '';
  var url = raw.trim();
  if (url.isEmpty) return '';
  if (url.startsWith('//')) {
    url = 'https:$url';
  } else if (url.startsWith('http://')) {
    url = 'https://${url.substring(7)}';
  }
  final uri = Uri.tryParse(url);
  if (uri == null || uri.host.isEmpty) return '';
  if (uri.scheme != 'https' && uri.scheme != 'http') return '';
  return url;
}

/// Последний валидный URL из InnerTube-массива `sources` / `thumbnails`.
String avatarUrlFromList(dynamic list) {
  if (list is! List) return '';
  for (final item in list.reversed) {
    final url = normalizeHttpUrl(item is Map ? item['url'] : item);
    if (url.isNotEmpty) return url;
  }
  return '';
}

/// Аватар из `decoratedAvatarViewModel` / `avatarViewModel` / `sources`.
String avatarUrlFromAvatarNode(dynamic node) {
  if (node is! Map) return '';
  final candidates = <dynamic>[
    node['decoratedAvatarViewModel']?['avatar']?['avatarViewModel']?['image']
        ?['sources'],
    node['avatarViewModel']?['image']?['sources'],
    node['image']?['sources'],
    node['sources'],
    node['thumbnail']?['thumbnails'],
  ];
  for (final c in candidates) {
    final url = avatarUrlFromList(c);
    if (url.isNotEmpty) return url;
  }
  final thumbs = node['thumbnails'];
  return avatarUrlFromList(thumbs);
}

/// Аватар канала из `videoRenderer` / `gridVideoRenderer` /
/// `playlistVideoRenderer` / `reelItemRenderer`.
String channelAvatarFromRenderer(Map<String, dynamic> renderer) {
  final direct = avatarUrlFromAvatarNode(renderer['avatar']);
  if (direct.isNotEmpty) return direct;

  final link = renderer['channelThumbnailSupportedRenderers']
      ?['channelThumbnailWithLinkRenderer'];
  if (link is Map) {
    final url = avatarUrlFromList(link['thumbnail']?['thumbnails']);
    if (url.isNotEmpty) return url;
  }

  for (final key in const [
    'channelThumbnail',
    'ownerThumbnail',
    'uploaderAvatar',
  ]) {
    final node = renderer[key];
    if (node is Map) {
      final url = avatarUrlFromList(node['thumbnails'] ?? node['sources']);
      if (url.isNotEmpty) return url;
    }
  }
  return '';
}

/// Аватар из `lockupViewModel` (современные видеокарточки канала/плейлиста).
String channelAvatarFromLockup(Map<String, dynamic> lockup) {
  final md = lockup['metadata']?['lockupMetadataViewModel'];
  if (md is Map) {
    final image = md['image'];
    final url = avatarUrlFromAvatarNode(image);
    if (url.isNotEmpty) return url;
    // A/B-варианты могут хранить decoratedAvatarViewModel глубже.
    final found = _findAvatarNode(image);
    if (found.isNotEmpty) return found;
  }
  return '';
}

String _findAvatarNode(dynamic node, [int depth = 0]) {
  if (depth > 8 || node == null) return '';
  if (node is Map) {
    for (final key in const [
      'decoratedAvatarViewModel',
      'avatarViewModel',
      'channelThumbnailWithLinkRenderer',
    ]) {
      if (node.containsKey(key)) {
        final url = avatarUrlFromAvatarNode(node[key]);
        if (url.isNotEmpty) return url;
      }
    }
    for (final v in node.values) {
      final url = _findAvatarNode(v, depth + 1);
      if (url.isNotEmpty) return url;
    }
  } else if (node is List) {
    for (final v in node) {
      final url = _findAvatarNode(v, depth + 1);
      if (url.isNotEmpty) return url;
    }
  }
  return '';
}

/// Аватар владельца видео из HTML watch-страницы (ytInitialData).
/// Сначала ищем `videoOwnerRenderer`, затем description/channelAvatar;
/// в самом конце — первый yt3-URL как безопасный fallback.
String channelAvatarFromWatchHtml(String html) {
  final patterns = <RegExp>[
    RegExp(
      r'"videoOwnerRenderer"\s*:\s*\{[\s\S]{0,16000}?"thumbnail"\s*:\s*\{\s*"thumbnails"\s*:\s*\[([\s\S]*?)\]',
    ),
    RegExp(
      r'"videoDescriptionHeaderRenderer"\s*:\s*\{[\s\S]{0,8000}?"channelThumbnail"\s*:\s*\{\s*"thumbnails"\s*:\s*\[([\s\S]*?)\]',
    ),
    RegExp(
      r'"channelAvatar"\s*:\s*\{\s*"thumbnails"\s*:\s*\[([\s\S]*?)\]',
    ),
  ];
  for (final p in patterns) {
    final m = p.firstMatch(html);
    if (m == null) continue;
    final url = _lastUrlInJsonFragment(m.group(1)!);
    if (url.isNotEmpty) return url;
  }
  final plain = RegExp(
    r'https://yt3\.(?:ggpht|googleusercontent)\.com/[A-Za-z0-9_\-./=?&%]+',
  ).firstMatch(html)?.group(0);
  return normalizeHttpUrl(plain);
}

String _lastUrlInJsonFragment(String fragment) {
  final matches =
      RegExp(r'"url"\s*:\s*"((?:[^"\\]|\\.)*)"').allMatches(fragment).toList();
  for (final m in matches.reversed) {
    final decoded = _decodeJsonString(m.group(1)!);
    final url = normalizeHttpUrl(decoded);
    if (url.isNotEmpty) return url;
  }
  return '';
}

String _decodeJsonString(String raw) {
  try {
    final decoded = jsonDecode('"$raw"');
    if (decoded is String) return decoded;
  } catch (_) {}
  return raw.replaceAll(r'\/', '/');
}

/// Best (largest) video thumbnail URL from a player/next thumbnails array.
/// Width/height are honoured when present; otherwise the last valid URL
/// wins (YouTube orders thumbnail arrays from small to large).
String thumbnailUrlFromList(dynamic list) {
  if (list is! List) return '';
  var bestUrl = '';
  var bestArea = -1;
  var bestWidth = -1;
  var bestHeight = -1;
  var fallbackUrl = '';
  for (final item in list) {
    final url = normalizeHttpUrl(item is Map ? item['url'] : item);
    if (url.isEmpty) continue;
    if (item is! Map) {
      fallbackUrl = url;
      continue;
    }
    final width = _positiveInt(item['width']);
    final height = _positiveInt(item['height']);
    if (width != null && height != null) {
      final area = width * height;
      final better = area > bestArea ||
          (area == bestArea &&
              (width > bestWidth ||
                  (width == bestWidth && height > bestHeight)));
      if (better) {
        bestArea = area;
        bestWidth = width;
        bestHeight = height;
        bestUrl = url;
      }
    } else {
      fallbackUrl = url;
    }
  }
  if (bestUrl.isNotEmpty) return bestUrl;
  return fallbackUrl;
}

int? _positiveInt(dynamic raw) {
  final value = raw is num ? raw.toInt() : int.tryParse(raw?.toString() ?? '');
  if (value == null || value <= 0) return null;
  return value;
}

/// Extracts the highest-resolution video cover URL from an InnerTube
/// player or next response (works for all clients: ANDROID_VR, VISIONOS,
/// IOS, TV, WEB — response shape is client-independent).
String thumbnailUrlFromInnerTubeResponse(Map<String, dynamic> response) {
  final direct = <dynamic>[
    response['videoDetails']?['thumbnail']?['thumbnails'],
    response['microformat']?['playerMicroformatRenderer']?['thumbnail']
        ?['thumbnails'],
    response['videoPrimaryInfoRenderer']?['thumbnail']?['thumbnails'],
  ];
  for (final list in direct) {
    final url = thumbnailUrlFromList(list);
    if (url.isNotEmpty) return url;
  }
  for (final item in _watchNextContents(response)) {
    if (item is! Map) continue;
    final primary = item['videoPrimaryInfoRenderer'];
    if (primary is Map) {
      final url = thumbnailUrlFromList(primary['thumbnail']?['thumbnails']);
      if (url.isNotEmpty) return url;
    }
    final secondary = item['videoSecondaryInfoRenderer'];
    if (secondary is Map) {
      final url = thumbnailUrlFromList(secondary['thumbnail']?['thumbnails']);
      if (url.isNotEmpty) return url;
    }
  }
  if (response.containsKey('contents')) {
    final primary = _findFirstByKey(response, 'videoPrimaryInfoRenderer');
    if (primary is Map) {
      final url = thumbnailUrlFromList(primary['thumbnail']?['thumbnails']);
      if (url.isNotEmpty) return url;
    }
    final details = _findFirstByKey(response, 'videoDetails');
    if (details is Map) {
      final url = thumbnailUrlFromList(details['thumbnail']?['thumbnails']);
      if (url.isNotEmpty) return url;
    }
  }
  return '';
}

/// Extracts the channel/author avatar URL from an InnerTube player or next
/// response. Player responses usually carry it only via microformat while
/// `/next` carries `videoOwnerRenderer.thumbnail.thumbnails`.
String authorAvatarUrlFromInnerTubeResponse(Map<String, dynamic> response) {
  final micro = response['microformat']?['playerMicroformatRenderer'];
  if (micro is Map) {
    for (final key in const [
      'ownerThumbnail',
      'channelThumbnail',
      'authorThumbnail',
      'avatar',
    ]) {
      final node = micro[key];
      if (node == null) continue;
      final url = avatarUrlFromAvatarNode(node);
      if (url.isNotEmpty) return url;
    }
  }

  for (final item in _watchNextContents(response)) {
    if (item is! Map) continue;
    final secondary = item['videoSecondaryInfoRenderer'];
    if (secondary is Map) {
      final owner = secondary['owner'];
      if (owner is Map) {
        final url = avatarUrlFromAvatarNode(owner['videoOwnerRenderer']);
        if (url.isNotEmpty) return url;
        final ownerUrl = avatarUrlFromAvatarNode(owner);
        if (ownerUrl.isNotEmpty) return ownerUrl;
      }
    }
  }

  final topOwner = response['videoOwnerRenderer'];
  if (topOwner != null) {
    final url = avatarUrlFromAvatarNode(topOwner);
    if (url.isNotEmpty) return url;
  }

  if (response.containsKey('contents')) {
    for (final key in const [
      'videoOwnerRenderer',
      'channelThumbnailWithLinkRenderer',
    ]) {
      final node = _findFirstByKey(response, key);
      if (node != null) {
        final url = avatarUrlFromAvatarNode(node);
        if (url.isNotEmpty) return url;
      }
    }
  }
  return '';
}

Iterable<dynamic> _watchNextContents(Map<String, dynamic> response) sync* {
  final twoColumn = response['contents']?['twoColumnWatchNextResults'];
  final results = twoColumn is Map ? twoColumn['results'] : null;
  final inner = results is Map ? results['results'] : null;
  final contents = inner is Map ? inner['contents'] : null;
  if (contents is List) yield* contents;

  final single = response['contents']?['singleColumnWatchNextResults'];
  final singleResults = single is Map ? single['results'] : null;
  final singleInner = singleResults is Map ? singleResults['results'] : null;
  final singleContents = singleInner is Map ? singleInner['contents'] : null;
  if (singleContents is List) yield* singleContents;
}

dynamic _findFirstByKey(
  dynamic node,
  String key, {
  int maxDepth = 12,
  int maxNodes = 4000,
}) {
  var visited = 0;
  dynamic walk(dynamic current, int depth) {
    if (depth > maxDepth || visited > maxNodes || current == null) return null;
    visited++;
    if (current is Map) {
      if (current.containsKey(key)) return current[key];
      for (final value in current.values) {
        final found = walk(value, depth + 1);
        if (found != null) return found;
        if (visited > maxNodes) return null;
      }
    } else if (current is List) {
      for (final value in current) {
        final found = walk(value, depth + 1);
        if (found != null) return found;
        if (visited > maxNodes) return null;
      }
    }
    return null;
  }

  return walk(node, 0);
}
