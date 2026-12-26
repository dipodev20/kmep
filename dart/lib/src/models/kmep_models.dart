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

/// KMEP core data models.
/// Один файл для старта — как модели разрастутся, режем на отдельные файлы,
/// но пока удобнее держать вместе.
library;

class KMEPStream {
  final String url;
  final String quality; // "1080p", "720p", "audio", "adaptive" (для HLS live)
  final String codec;
  final String type; // "video" | "audio" | "hls"
  final int itag;
  final int? width;
  final int? height;
  final int? bitrate;
  final String mimeType;
  final bool isLive;
  final int? contentLength;

  const KMEPStream({
    required this.url,
    required this.quality,
    required this.codec,
    required this.type,
    required this.itag,
    required this.mimeType,
    this.width,
    this.height,
    this.bitrate,
    this.isLive = false,
    this.contentLength,
  });

  Map<String, dynamic> toJson() => {
        'url': url,
        'quality': quality,
        'codec': codec,
        'type': type,
        'itag': itag,
        'width': width,
        'height': height,
        'bitrate': bitrate,
        'mimeType': mimeType,
        'isLive': isLive,
        'contentLength': contentLength,
      };
}

/// One resolved media track from a specific InnerTube client.
class StreamTrack {
  final String url;
  final String client;
  final int itag;
  final String mimeType;
  final int? bitrate;
  final int? width;
  final int? height;
  final bool hasVideo;
  final bool hasAudio;
  final bool isMuxed;
  final int? contentLength;

  final bool suspicious;

  const StreamTrack({
    required this.url,
    required this.client,
    required this.itag,
    required this.mimeType,
    this.bitrate,
    this.width,
    this.height,
    this.hasVideo = false,
    this.hasAudio = false,
    this.isMuxed = false,
    this.contentLength,
    this.suspicious = false,
  });

  StreamTrack copyWith({bool? suspicious}) => StreamTrack(
        url: url,
        client: client,
        itag: itag,
        mimeType: mimeType,
        bitrate: bitrate,
        width: width,
        height: height,
        hasVideo: hasVideo,
        hasAudio: hasAudio,
        isMuxed: isMuxed,
        contentLength: contentLength,
        suspicious: suspicious ?? this.suspicious,
      );

  Map<String, dynamic> toJson() => {
        'url': url,
        'client': client,
        'itag': itag,
        'mimeType': mimeType,
        'bitrate': bitrate,
        'width': width,
        'height': height,
        'hasVideo': hasVideo,
        'hasAudio': hasAudio,
        'isMuxed': isMuxed,
        'contentLength': contentLength,
        'suspicious': suspicious,
      };
}

/// A playable bundle candidate: either one muxed stream or a matching
/// video-only + audio-only pair. Lower [priority] means more preferred.
class StreamBundleCandidate {
  final StreamTrack? muxed;
  final StreamTrack? video;
  final StreamTrack? audio;
  final int priority;

  const StreamBundleCandidate({
    this.muxed,
    this.video,
    this.audio,
    this.priority = 0,
  });

  bool get isComplete => muxed != null || (video != null && audio != null);

  Map<String, dynamic> toJson() => {
        'muxed': muxed?.toJson(),
        'video': video?.toJson(),
        'audio': audio?.toJson(),
        'priority': priority,
      };
}

/// Aggregated result of the parallel multi-client extraction pipeline.
class StreamBundle {
  final String videoId;
  final String title;
  final String channelName;
  final int duration;
  final bool isLive;
  final List<StreamBundleCandidate> candidates;
  final Map<String, dynamic> metadata;

  /// Primary client that served the best playable candidate (muxed or
  /// video track). See [metadata] for the full list of responding clients.
  final String? servedBy;

  const StreamBundle({
    required this.videoId,
    required this.title,
    required this.channelName,
    required this.duration,
    required this.isLive,
    required this.candidates,
    required this.metadata,
    this.servedBy,
  });

  Duration get durationAsDuration => Duration(seconds: duration);
  StreamBundleCandidate? get best =>
      candidates.isEmpty ? null : candidates.first;

  /// Best available video thumbnail/cover URL (highest resolution
  /// reported by InnerTube player/next), or null when unavailable.
  String? get thumbnailUrl {
    final value = metadata['thumbnailUrl'];
    return value is String && value.isNotEmpty ? value : null;
  }

  /// Channel/author avatar URL (from InnerTube player/next, with watch
  /// metadata fallback), or null when unavailable.
  String? get authorAvatarUrl {
    final value = metadata['authorAvatarUrl'];
    return value is String && value.isNotEmpty ? value : null;
  }

  /// `microformat.playerMicroformatRenderer.isShortsEligible` — data flag
  /// (not a duration heuristic), null when the response didn't include it.
  bool? get isShortsEligible {
    final value = metadata['isShortsEligible'];
    return value is bool ? value : null;
  }

  /// `microformat.playerMicroformatRenderer.isFamilySafe`; false is used
  /// as an age/mature-content hint for skipping Shorts.
  bool? get isFamilySafe {
    final value = metadata['isFamilySafe'];
    return value is bool ? value : null;
  }
}

class VideoInfo {
  final String videoId;
  final String title;
  final String description;
  final int durationSeconds;
  final int viewCount;
  final String? publishDate;
  final String channelId;
  final String channelName;
  final String? channelAvatar;
  final List<String> thumbnails;
  final List<String> tags;
  final String? category;
  final int? likes;
  final bool isLive;

  /// `isShortsEligible` data flag: true/false when YouTube sent it,
  /// null when unknown (bot-check, missing microformat, etc.).
  final bool? isShort;
  final List<KMEPStream> streams;
  final String? hlsManifestUrl;

  const VideoInfo({
    required this.videoId,
    required this.title,
    required this.description,
    required this.durationSeconds,
    required this.viewCount,
    required this.channelId,
    required this.channelName,
    required this.thumbnails,
    required this.tags,
    required this.streams,
    this.publishDate,
    this.channelAvatar,
    this.category,
    this.likes,
    this.isLive = false,
    this.isShort,
    this.hlsManifestUrl,
  });
}

class ChannelInfo {
  final String channelId;
  final String name;
  final String? handle;
  final List<String> avatars;
  final String? banner;
  final int? subscriberCount;
  final int? videoCount;
  final String description;
  final List<String> links;
  final List<String> tabs;
  final String? primaryLinkId;

  const ChannelInfo({
    required this.channelId,
    required this.name,
    required this.avatars,
    required this.description,
    required this.links,
    required this.tabs,
    this.handle,
    this.banner,
    this.subscriberCount,
    this.videoCount,
    this.primaryLinkId,
  });
}

/// One page of a channel's video tab (or shorts/live tab). Videos come
/// as lightweight [VideoSearchResult] cards; [continuation] paginates.
class ChannelVideosPage {
  final List<VideoSearchResult> videos;
  final String? continuation;
  const ChannelVideosPage({required this.videos, this.continuation});
}

/// A YouTube playlist: header metadata plus the first page of videos.
/// Paginate the item list with [continuation].
class PlaylistInfo {
  final String playlistId;
  final String title;
  final String description;
  final String channelId;
  final String channelName;
  final String? channelAvatarUrl;
  final int videoCount;
  final String viewCountText;
  final List<VideoSearchResult> videos;
  final String? continuation;

  const PlaylistInfo({
    required this.playlistId,
    required this.title,
    required this.description,
    required this.channelId,
    required this.channelName,
    required this.videoCount,
    required this.viewCountText,
    required this.videos,
    this.channelAvatarUrl,
    this.continuation,
  });
}

/// One page of a playlist's videos, as lightweight cards.
class PlaylistVideosPage {
  final List<VideoSearchResult> videos;
  final String? continuation;
  const PlaylistVideosPage({required this.videos, this.continuation});
}

/// One page of comments for a video. [items] are top-level threads;
/// each thread's [CommentInfo.replies] contains the first batch of
/// replies YouTube sends inline (often empty until you fetch the
/// replies continuation — see [CommentInfo.repliesContinuation]).
class CommentsPage {
  final List<CommentInfo> items;
  final String? continuation;
  const CommentsPage({required this.items, this.continuation});
}

class CommentInfo {
  final String commentId;
  final String authorName;
  final String authorChannelId;
  final String? authorAvatar;
  final String text;
  final int likeCount;
  final int replyCount;
  final bool isHearted;
  final bool isPinned;
  final bool isVerifiedAuthor;
  final String? publishedTime;
  final List<CommentInfo> replies;

  /// Opaque continuation token to fetch MORE replies for this thread —
  /// pass it to `Kmep.getCommentReplies`. Null when YouTube sent all
  /// replies inline (or there are none).
  final String? repliesContinuation;

  const CommentInfo({
    required this.commentId,
    required this.authorName,
    required this.authorChannelId,
    required this.text,
    required this.likeCount,
    required this.replyCount,
    this.authorAvatar,
    this.isHearted = false,
    this.isPinned = false,
    this.isVerifiedAuthor = false,
    this.publishedTime,
    this.replies = const [],
    this.repliesContinuation,
  });
}

/// Lightweight video card as returned by search/shorts-feed — this is
/// what YouTube's own search results give you (no streams, no full
/// description). Call [Kmep.getVideo] with [videoId] if you need the
/// full [VideoInfo] with resolved streams.
class VideoSearchResult {
  final String videoId;
  final String title;
  final String channelName;

  /// Нормализованный URL аватарки канала ('' если YouTube его не отдал).
  final String channelAvatar;
  final int durationSeconds;
  final int viewCount;
  final String thumbnailUrl;
  final String uploadDate;
  final bool isShort;

  /// Current live broadcast (metadata badge LIVE_NOW), not title heuristics.
  final bool isLive;

  /// Finished live broadcast (localized "Streamed ..." marker in
  /// `publishedTimeText`), distinct from a regular uploaded video.
  final bool isStreamRecording;

  /// Concurrent viewers for a live broadcast, when YouTube exposes it.
  final int liveViewerCount;

  /// Age/mature restriction hint from response data (isFamilySafe=false
  /// or age playability error). Such Shorts are skipped in sequences.
  final bool isAgeRestricted;

  const VideoSearchResult({
    required this.videoId,
    required this.title,
    required this.channelName,
    required this.durationSeconds,
    required this.viewCount,
    required this.thumbnailUrl,
    required this.uploadDate,
    this.channelAvatar = '',
    this.isShort = false,
    this.isLive = false,
    this.isStreamRecording = false,
    this.liveViewerCount = 0,
    this.isAgeRestricted = false,
  });

  Map<String, dynamic> toJson() => {
        'videoId': videoId,
        'title': title,
        'channelName': channelName,
        'channelAvatar': channelAvatar,
        'durationSeconds': durationSeconds,
        'viewCount': viewCount,
        'thumbnailUrl': thumbnailUrl,
        'uploadDate': uploadDate,
        'isShort': isShort,
        'isLive': isLive,
        'isStreamRecording': isStreamRecording,
        'liveViewerCount': liveViewerCount,
        'isAgeRestricted': isAgeRestricted,
      };
}

/// One inline run inside a live chat message: either plain text (including
/// standard Unicode emoji) or a custom channel emoji image.
class LiveChatRun {
  final String text;
  final String? emojiUrl;
  final bool isCustomEmoji;

  const LiveChatRun({
    this.text = '',
    this.emojiUrl,
    this.isCustomEmoji = false,
  });

  Map<String, dynamic> toJson() => {
        'text': text,
        if (emojiUrl != null) 'emojiUrl': emojiUrl,
        'isCustomEmoji': isCustomEmoji,
      };
}

/// One read-only live chat message from `live_chat/get_live_chat`.
class LiveChatMessage {
  final String id;
  final String authorName;
  final String authorPhoto;
  final String text;
  final List<LiveChatRun> runs;
  final String authorChannelId;
  final int timestampUsec;
  final bool isSuperChat;
  final bool isMembership;

  bool get isPriority => isSuperChat || isMembership;

  const LiveChatMessage({
    required this.id,
    required this.authorName,
    required this.authorPhoto,
    required this.text,
    this.runs = const [],
    this.authorChannelId = '',
    this.timestampUsec = 0,
    this.isSuperChat = false,
    this.isMembership = false,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'authorName': authorName,
        'authorPhoto': authorPhoto,
        'text': text,
        'runs': runs.map((r) => r.toJson()).toList(),
        'authorChannelId': authorChannelId,
        'timestampUsec': timestampUsec,
        'isSuperChat': isSuperChat,
        'isMembership': isMembership,
      };
}

/// Start/poll result for a live broadcast chat. [continuation] is the
/// token for the next `get_live_chat` request; null means chat/stream ended.
class LiveChatStart {
  final String? continuation;
  final int? viewerCount;
  final bool isLive;
  final bool statusKnown;
  final String title;
  final String channelName;

  const LiveChatStart({
    this.continuation,
    this.viewerCount,
    this.isLive = false,
    this.statusKnown = false,
    this.title = '',
    this.channelName = '',
  });
}

class LiveChatPage {
  final List<LiveChatMessage> messages;
  final String? continuation;
  final bool ended;
  final Duration? pollInterval;

  const LiveChatPage({
    required this.messages,
    this.continuation,
    this.ended = false,
    this.pollInterval,
  });
}

class SearchResultPage {
  final List<VideoSearchResult> results;
  final String? continuation;
  final int? estimatedResults;

  const SearchResultPage({
    required this.results,
    this.continuation,
    this.estimatedResults,
  });
}

/// Коды ошибок из спецификации KMEP §10.
enum KMEPErrorCode {
  ok,
  partial,
  nsigFail,
  poRequired,
  potFail,
  sabrOnly,
  unavailable,
  channelUnavailable,
  commentsUnavailable,
  searchUnavailable,
  rateLimited,
  networkError,
  parseError,
  playlistUnavailable,
  botCheck,
  noStreams,
  geo,
  age,
  timeout,
  http403,
  jsError,
  unknown,
}

extension KMEPErrorCodeReason on KMEPErrorCode {
  /// Stable upper-case reason code for logs/diagnostics.
  String get reasonCode => switch (this) {
        KMEPErrorCode.ok => 'OK',
        KMEPErrorCode.partial => 'PARTIAL',
        KMEPErrorCode.nsigFail => 'JS_ERROR',
        KMEPErrorCode.poRequired => 'PO_REQUIRED',
        KMEPErrorCode.potFail => 'POT_FAIL',
        KMEPErrorCode.sabrOnly => 'NO_STREAMS',
        KMEPErrorCode.unavailable => 'UNAVAILABLE',
        KMEPErrorCode.channelUnavailable => 'CHANNEL_UNAVAILABLE',
        KMEPErrorCode.commentsUnavailable => 'COMMENTS_UNAVAILABLE',
        KMEPErrorCode.searchUnavailable => 'SEARCH_UNAVAILABLE',
        KMEPErrorCode.rateLimited => 'RATE_LIMITED',
        KMEPErrorCode.networkError => 'NETWORK_ERROR',
        KMEPErrorCode.parseError => 'PARSE_ERROR',
        KMEPErrorCode.playlistUnavailable => 'PLAYLIST_UNAVAILABLE',
        KMEPErrorCode.botCheck => 'BOT_CHECK',
        KMEPErrorCode.noStreams => 'NO_STREAMS',
        KMEPErrorCode.geo => 'GEO',
        KMEPErrorCode.age => 'AGE',
        KMEPErrorCode.timeout => 'TIMEOUT',
        KMEPErrorCode.http403 => 'HTTP_403',
        KMEPErrorCode.jsError => 'JS_ERROR',
        KMEPErrorCode.unknown => 'UNKNOWN',
      };
}

class KMEPException implements Exception {
  final KMEPErrorCode code;
  final String message;
  final String? clientId; // какой клиент словил ошибку
  final Object? cause;

  const KMEPException(this.code, this.message, {this.clientId, this.cause});

  @override
  String toString() => 'KMEPException($code, client=$clientId): $message';
}

/// Direct playable download links derived from a [StreamBundle]: either
/// a muxed URL, or separate best video-only / audio-only URLs.
class DownloadLinks {
  final String videoId;
  final StreamTrack? muxed;
  final StreamTrack? video;
  final StreamTrack? audio;
  final StreamBundle bundle;

  const DownloadLinks({
    required this.videoId,
    required this.bundle,
    this.muxed,
    this.video,
    this.audio,
  });

  String? get muxedUrl => muxed?.url;
  String? get videoUrl => video?.url;
  String? get audioUrl => audio?.url;
  bool get hasVideo => video != null || muxed != null;
  bool get hasAudio => audio != null || (muxed?.hasAudio ?? false);
}
