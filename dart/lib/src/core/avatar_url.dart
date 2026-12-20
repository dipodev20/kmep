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
  final matches = RegExp(r'"url"\s*:\s*"((?:[^"\\]|\\.)*)"')
      .allMatches(fragment)
      .toList();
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
