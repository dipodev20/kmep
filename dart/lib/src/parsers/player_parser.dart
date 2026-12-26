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

import '../models/kmep_models.dart';

/// Разбирает сырой playerResponse (JSON от /youtubei/v1/player) в VideoInfo.
/// Потоки здесь ещё "сырые" — url может быть подписан (signatureCipher) или
/// содержать n-sig параметр; расшифровка — забота StreamResolver, не парсера.
class PlayerParser {
  static VideoInfo parse(Map<String, dynamic> response,
      {required String fallbackVideoId}) {
    final playabilityStatus =
        response['playabilityStatus'] as Map<String, dynamic>?;
    final status = playabilityStatus?['status'] as String?;

    if (status == 'ERROR' || status == 'LOGIN_REQUIRED') {
      final reason = playabilityStatus?['reason']?.toString() ??
          'Video unavailable ($status)';
      throw KMEPException(
        _classifyPlayabilityError(playabilityStatus, reason),
        reason,
      );
    }

    final videoDetails =
        response['videoDetails'] as Map<String, dynamic>? ?? {};
    final microformat = (response['microformat']
            as Map<String, dynamic>?)?['playerMicroformatRenderer']
        as Map<String, dynamic>?;

    final streamingData = response['streamingData'] as Map<String, dynamic>?;
    final isLive =
        videoDetails['isLive'] == true || videoDetails['isLiveContent'] == true;

    final rawStreams = <Map<String, dynamic>>[
      ...?(streamingData?['formats'] as List?)?.cast<Map<String, dynamic>>(),
      ...?(streamingData?['adaptiveFormats'] as List?)
          ?.cast<Map<String, dynamic>>(),
    ];

    final streams = <KMEPStream>[];
    for (final fmt in rawStreams) {
      final url = fmt['url'] as String?;
      // Форматы без url (cipher до резолва, SABR-дескрипторы) не являются
      // проигрываемыми — не превращаем их в стримы с пустым url, иначе
      // оркестратор посчитает такой ответ успехом. Сырьё доступно через
      // rawFormats().
      if (url == null) continue;
      final mimeType = fmt['mimeType'] as String? ?? '';
      final isAudio = mimeType.startsWith('audio/');
      streams.add(KMEPStream(
        url: url,
        quality:
            (fmt['qualityLabel'] as String?) ?? (isAudio ? 'audio' : 'unknown'),
        codec: _extractCodec(mimeType),
        type: isAudio ? 'audio' : 'video',
        itag: (fmt['itag'] as num?)?.toInt() ?? 0,
        width: (fmt['width'] as num?)?.toInt(),
        height: (fmt['height'] as num?)?.toInt(),
        bitrate: (fmt['bitrate'] as num?)?.toInt(),
        mimeType: mimeType,
        contentLength: int.tryParse(fmt['contentLength']?.toString() ?? ''),
      ));
    }

    final hlsManifestUrl = streamingData?['hlsManifestUrl'] as String?;
    if (hlsManifestUrl != null && hlsManifestUrl.trim().isNotEmpty) {
      streams.add(KMEPStream(
        url: hlsManifestUrl,
        quality: 'adaptive',
        codec: 'hls',
        type: 'hls',
        itag: 0,
        mimeType: 'application/x-mpegURL',
        isLive: isLive,
      ));
    }

    final thumbnails = <String>[
      ...?(videoDetails['thumbnail']?['thumbnails'] as List?)
          ?.map((t) => t['url'] as String?)
          .whereType<String>(),
    ];

    return VideoInfo(
      videoId: (videoDetails['videoId'] as String?) ?? fallbackVideoId,
      title: (videoDetails['title'] as String?) ?? '',
      description: (videoDetails['shortDescription'] as String?) ?? '',
      durationSeconds:
          int.tryParse(videoDetails['lengthSeconds']?.toString() ?? '') ?? 0,
      viewCount: int.tryParse(videoDetails['viewCount']?.toString() ?? '') ?? 0,
      publishDate: microformat?['publishDate'] as String?,
      channelId: (videoDetails['channelId'] as String?) ?? '',
      channelName: (videoDetails['author'] as String?) ?? '',
      channelAvatar: null,
      thumbnails: thumbnails,
      tags: ((videoDetails['keywords'] as List?)?.cast<String>()) ?? const [],
      category: microformat?['category'] as String?,
      isLive: isLive,
      isShort: isShortsEligibleResponse(response),
      streams: streams,
      hlsManifestUrl: hlsManifestUrl,
    );
  }

  /// Data flag from `microformat.playerMicroformatRenderer.isShortsEligible`
  /// (and the newer `videoDetails.isShortsEligible` fallback). Never uses
  /// duration/title heuristics. Returns null when data is missing
  /// (unknown, e.g. bot-check) — not false.
  static bool? isShortsEligibleResponse(Map<String, dynamic> response) {
    final mf = (response['microformat'] as Map?)?['playerMicroformatRenderer'];
    if (mf is Map && mf['isShortsEligible'] is bool) {
      return mf['isShortsEligible'] as bool;
    }
    final vd = response['videoDetails'];
    if (vd is Map && vd['isShortsEligible'] is bool) {
      return vd['isShortsEligible'] as bool;
    }
    return null;
  }

  /// True when playabilityStatus points to an age gate (LOGIN_REQUIRED/
  /// ERROR/UNPLAYABLE with age reason or desktopLegacyAgeGateReason).
  static bool isAgeRestrictedResponse(Map<String, dynamic> response) {
    final psRaw = response['playabilityStatus'];
    if (psRaw is! Map) return false;
    final ps = psRaw.cast<String, dynamic>();
    final status = ps['status']?.toString();
    if (status == 'OK') return false;
    final reason =
        ps['reason']?.toString() ?? 'Video unavailable (${status ?? ''})';
    return _classifyPlayabilityError(ps, reason) == KMEPErrorCode.age;
  }

  static List<Map<String, dynamic>> rawFormats(Map<String, dynamic> response) {
    final streamingData = response['streamingData'] as Map<String, dynamic>?;
    return <Map<String, dynamic>>[
      ...?(streamingData?['formats'] as List?)?.cast<Map<String, dynamic>>(),
      ...?(streamingData?['adaptiveFormats'] as List?)
          ?.cast<Map<String, dynamic>>(),
    ];
  }

  static KMEPErrorCode _classifyPlayabilityError(
      Map<String, dynamic>? playabilityStatus, String reason) {
    final ageGate = playabilityStatus?['desktopLegacyAgeGateReason'];
    if (ageGate == true ||
        (ageGate is num && ageGate != 0) ||
        (ageGate is String && ageGate.isNotEmpty && ageGate != '0')) {
      return KMEPErrorCode.age;
    }
    final lower = _playabilityText(playabilityStatus, reason).toLowerCase();
    // Слово age именно как слово: иначе "page"/"message" в errorScreen
    // дают ложное AGE (например, на bot-check странице).
    final hasAgeWord =
        RegExp(r'(^|[^a-z])age([^a-z]|$)').hasMatch(lower);
    if (hasAgeWord ||
        lower.contains('confirm your age') ||
        lower.contains('age-restricted') ||
        lower.contains('age restricted') ||
        lower.contains('возраст') ||
        lower.contains('взросл') ||
        lower.contains('18+') ||
        lower.contains('inappropriate for some users') ||
        lower.contains('mature')) {
      return KMEPErrorCode.age;
    }
    if (lower.contains('bot') ||
        lower.contains('unusual traffic') ||
        lower.contains('not a robot') ||
        lower.contains('робот') ||
        lower.contains('не бот') ||
        (lower.contains('sign in to confirm') && !lower.contains('age'))) {
      return KMEPErrorCode.botCheck;
    }
    if (lower.contains('country') ||
        lower.contains('region') ||
        lower.contains('geo') ||
        lower.contains('location') ||
        lower.contains('not available in your') ||
        lower.contains('стране') ||
        lower.contains('регион') ||
        lower.contains('местоположен')) {
      return KMEPErrorCode.geo;
    }
    if (lower.contains('restricted')) {
      return KMEPErrorCode.age;
    }
    return KMEPErrorCode.unavailable;
  }

  static String _playabilityText(
      Map<String, dynamic>? playabilityStatus, String reason) {
    if (playabilityStatus == null) return reason;
    final buffer = StringBuffer(reason);
    for (final key in const ['subreason', 'errorScreen']) {
      final value = playabilityStatus[key];
      if (value == null) continue;
      buffer.write(' ');
      buffer.write(value is String ? value : value.toString());
    }
    return buffer.toString();
  }

  static String _extractCodec(String mimeType) {
    final match = RegExp('codecs="([^"]+)"').firstMatch(mimeType);
    return match?.group(1) ?? 'unknown';
  }
}
