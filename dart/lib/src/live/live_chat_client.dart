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
import '../models/kmep_models.dart';

/// Read-only YouTube live chat client. Uses the WEB InnerTube client:
/// `/next` supplies the initial continuation + live viewer count, then
/// `/live_chat/get_live_chat` is polled with the returned invalidation
/// continuation (~10s). This is a different protocol from comments.
class LiveChatClient {
  final InnerTubeClient _client;
  final String _hl;
  final String _gl;

  LiveChatClient({
    String hl = 'en',
    String gl = 'US',
    http.Client? httpClient,
  })  : _hl = hl,
        _gl = gl,
        _client = InnerTubeClient(
          ClientRegistry.resolved('WEB'),
          httpClient: httpClient,
        );

  /// Initial chat continuation + live status/viewer count for [videoId].
  Future<LiveChatStart> start(String videoId) async {
    final resp = await _client.fetchNext(videoId, hl: _hl, gl: _gl);
    return parseLiveChatStart(resp);
  }

  /// Lightweight status refresh (viewer count / whether still live) without
  /// changing the chat continuation already being polled.
  Future<LiveChatStart> status(String videoId) async {
    final resp = await _client.fetchNext(videoId, hl: _hl, gl: _gl);
    final start = parseLiveChatStart(resp);
    return LiveChatStart(
      viewerCount: start.viewerCount,
      isLive: start.isLive,
      title: start.title,
      channelName: start.channelName,
    );
  }

  /// Polls chat with [continuation] from [start] or a previous page.
  Future<LiveChatPage> poll(String continuation) async {
    final resp = await _client.fetchLiveChat(continuation, hl: _hl, gl: _gl);
    return parseLiveChatPage(resp);
  }

  void close() => _client.close();
}

/// Extracts initial continuation, viewer count and live flag from `/next`.
LiveChatStart parseLiveChatStart(Map<String, dynamic> response) {
  String? continuation;
  int? viewerCount;
  bool isLive = false;
  String title = '';
  String channelName = '';

  void walk(dynamic node) {
    if (node is Map) {
      final lc = node['liveChatRenderer'];
      if (lc is Map && continuation == null) {
        final conts = lc['continuations'];
        if (conts is List) {
          for (final c in conts) {
            final tok = _continuationFromMap(c);
            if (tok != null && tok.isNotEmpty) {
              continuation = tok;
              break;
            }
          }
        }
      }
      final primary = node['videoPrimaryInfoRenderer'];
      if (primary is Map && title.isEmpty) {
        title = _fullRunsText(primary['title']) ?? '';
        final vc = primary['viewCount'];
        if (vc is Map && vc['videoViewCountRenderer'] is Map) {
          final v = vc['videoViewCountRenderer'] as Map;
          isLive = v['isLive'] == true;
          final original = v['originalViewCount'];
          if (original is num) {
            viewerCount = original.toInt();
          } else if (original != null) {
            viewerCount = int.tryParse(original.toString());
          }
          if (viewerCount == null) {
            final text = _fullRunsText(v['viewCount']);
            if (text != null) {
              final parsed = _parseDigits(text);
              if (parsed > 0) viewerCount = parsed;
            }
          }
        }
      }
      final secondary = node['videoSecondaryInfoRenderer'];
      if (secondary is Map && channelName.isEmpty) {
        final owner = secondary['owner'];
        if (owner is Map) {
          final vor = owner['videoOwnerRenderer'];
          if (vor is Map) {
            channelName = _fullRunsText(vor['title']) ?? '';
          }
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
  return LiveChatStart(
    continuation: continuation,
    viewerCount: viewerCount,
    isLive: continuation != null || isLive,
    title: title,
    channelName: channelName,
  );
}

/// Parses one `/live_chat/get_live_chat` response into messages + next token.
LiveChatPage parseLiveChatPage(Map<String, dynamic> response) {
  final messages = <LiveChatMessage>[];
  final seenIds = <String>{};
  String? nextContinuation;
  bool ended = false;

  Map? lcc;
  void findLcc(dynamic node) {
    if (lcc != null) return;
    if (node is Map) {
      final c = node['liveChatContinuation'];
      if (c is Map) {
        lcc = c;
        return;
      }
      for (final v in node.values) {
        findLcc(v);
        if (lcc != null) return;
      }
    } else if (node is List) {
      for (final v in node) {
        findLcc(v);
        if (lcc != null) return;
      }
    }
  }

  findLcc(response);
  final chat = lcc;
  if (chat == null) {
    return const LiveChatPage(messages: [], continuation: null, ended: true);
  }

  final conts = chat['continuations'];
  if (conts is List) {
    for (final c in conts) {
      final tok = _continuationFromMap(c);
      if (tok != null && tok.isNotEmpty) {
        nextContinuation = tok;
        break;
      }
    }
  }
  if (nextContinuation == null) ended = true;

  final actions = chat['actions'];
  if (actions is List) {
    for (final action in actions) {
      if (action is! Map) continue;
      final add = action['addChatItemAction'];
      if (add is! Map) continue;
      final item = add['item'];
      if (item is! Map) continue;
      final msg = _messageFromItem(item);
      if (msg == null) continue;
      if (msg.id.isNotEmpty && !seenIds.add(msg.id)) continue;
      messages.add(msg);
    }
  }

  return LiveChatPage(
    messages: messages,
    continuation: nextContinuation,
    ended: ended,
  );
}

LiveChatMessage? _messageFromItem(Map item) {
  final text = item['liveChatTextMessageRenderer'];
  if (text is Map) {
    final id = text['id']?.toString() ?? '';
    final message = _fullRunsText(text['message']) ?? '';
    final author = _fullRunsText(text['authorName']) ?? '';
    final ts = int.tryParse(text['timestampUsec']?.toString() ?? '') ?? 0;
    return LiveChatMessage(
      id: id,
      authorName: author,
      authorPhoto: _authorPhoto(text),
      text: message,
      authorChannelId: text['authorExternalChannelId']?.toString() ?? '',
      timestampUsec: ts,
    );
  }
  final paid = item['liveChatPaidMessageRenderer'];
  if (paid is Map) {
    final id = paid['id']?.toString() ?? '';
    final message = _fullRunsText(paid['message']) ?? '';
    final amount = _fullRunsText(paid['purchaseAmountText']) ?? '';
    final author = _fullRunsText(paid['authorName']) ?? '';
    final ts = int.tryParse(paid['timestampUsec']?.toString() ?? '') ?? 0;
    return LiveChatMessage(
      id: id,
      authorName: author,
      authorPhoto: _authorPhoto(paid),
      text: amount.isNotEmpty
          ? (message.isNotEmpty ? '$message · $amount' : amount)
          : message,
      authorChannelId: paid['authorExternalChannelId']?.toString() ?? '',
      timestampUsec: ts,
    );
  }
  final member = item['liveChatMembershipItemRenderer'];
  if (member is Map) {
    final id = member['id']?.toString() ?? '';
    final message = _fullRunsText(member['message']) ??
        _fullRunsText(member['headerSubtext']) ??
        '';
    final author = _fullRunsText(member['authorName']) ?? '';
    final ts = int.tryParse(member['timestampUsec']?.toString() ?? '') ?? 0;
    return LiveChatMessage(
      id: id,
      authorName: author,
      authorPhoto: _authorPhoto(member),
      text: message,
      authorChannelId: member['authorExternalChannelId']?.toString() ?? '',
      timestampUsec: ts,
    );
  }
  return null;
}

String _authorPhoto(Map r) {
  final photo = r['authorPhoto'];
  if (photo is Map && photo['thumbnails'] is List) {
    final list = photo['thumbnails'] as List;
    if (list.isNotEmpty && list.last is Map) {
      return normalizeHttpUrl((list.last as Map)['url']?.toString() ?? '');
    }
  }
  return '';
}

String? _continuationFromMap(dynamic c) {
  if (c is! Map) return null;
  for (final key in const [
    'invalidationContinuationData',
    'reloadContinuationData',
    'timedContinuationData',
  ]) {
    final data = c[key];
    if (data is Map) {
      final t = data['continuation'];
      if (t is String && t.isNotEmpty) return t;
    }
  }
  return null;
}

/// Concatenates every run (text and emoji) from a `{runs:[...]}` or
/// `{simpleText:...}` node.
String? _fullRunsText(dynamic obj) {
  if (obj is! Map) return null;
  final simple = obj['simpleText'];
  if (simple is String) return simple;
  final runs = obj['runs'];
  if (runs is! List) return null;
  final buf = StringBuffer();
  for (final r in runs) {
    if (r is! Map) continue;
    final t = r['text'];
    if (t is String) {
      buf.write(t);
      continue;
    }
    final e = r['emoji'];
    if (e is Map) {
      final shortcuts = e['shortcuts'];
      if (shortcuts is List && shortcuts.isNotEmpty) {
        buf.write(shortcuts.first.toString());
      } else {
        final id = e['emojiId']?.toString() ?? '';
        if (id.contains('/')) {
          buf.write(':${id.split('/').last}:');
        } else if (id.isNotEmpty) {
          buf.write(id);
        }
      }
    }
  }
  return buf.toString();
}

int _parseDigits(String text) {
  final digits = text.replaceAll(RegExp('[^0-9]'), '');
  if (digits.isEmpty) return 0;
  return int.tryParse(digits) ?? 0;
}
