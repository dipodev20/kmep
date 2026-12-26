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

import 'dart:convert';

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
  /// Fetches the popout page to pick the unfiltered "Live chat" continuation
  /// (all messages), falling back to `/next`'s default continuation.
  Future<LiveChatStart> start(
    String videoId, {
    bool allMessages = false,
  }) async {
    final resp = await _client.fetchNext(videoId, hl: _hl, gl: _gl);
    final start = parseLiveChatStart(resp);
    if (!start.isLive || !allMessages) return start;
    String? allChat;
    try {
      final uri = Uri.https('www.youtube.com', '/live_chat', {
        'is_popout': '1',
        'v': videoId,
        'hl': _hl,
        'gl': _gl,
      });
      final html = await _client.fetchText(uri);
      allChat = parseAllChatContinuation(html);
    } catch (_) {}
    if (allChat == null || allChat.isEmpty) return start;
    return LiveChatStart(
      continuation: allChat,
      viewerCount: start.viewerCount,
      isLive: start.isLive,
      statusKnown: start.statusKnown,
      title: start.title,
      channelName: start.channelName,
    );
  }

  /// Lightweight status refresh (viewer count / whether still live) without
  /// changing the chat continuation already being polled.
  Future<LiveChatStart> status(String videoId) async {
    final resp = await _client.fetchNext(videoId, hl: _hl, gl: _gl);
    return parseLiveChatStart(resp);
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
  bool liveFlag = false;
  bool sawPrimary = false;
  bool sawViewCount = false;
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
      if (primary is Map && !sawPrimary) {
        sawPrimary = true;
        title = _fullRunsText(primary['title']) ?? '';
        final vc = primary['viewCount'];
        if (vc is Map && vc['videoViewCountRenderer'] is Map) {
          sawViewCount = true;
          final v = vc['videoViewCountRenderer'] as Map;
          liveFlag = v['isLive'] == true;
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
  // Ended broadcasts can still expose a chat replay renderer. The reliable
  // live flag is `videoViewCountRenderer.isLive`; only fall back to the
  // chat continuation when YouTube omitted the view-count renderer.
  final isLive = liveFlag || (!sawViewCount && continuation != null);
  final statusKnown = sawPrimary || sawViewCount || continuation != null;
  return LiveChatStart(
    continuation: continuation,
    viewerCount: viewerCount,
    isLive: isLive,
    statusKnown: statusKnown,
    title: title,
    channelName: channelName,
  );
}

/// Parses one `/live_chat/get_live_chat` response into messages + next token.
LiveChatPage parseLiveChatPage(Map<String, dynamic> response) {
  final messages = <LiveChatMessage>[];
  final seenIds = <String>{};
  String? nextContinuation;
  int? timeoutMs;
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
        timeoutMs = _timeoutFromMap(c);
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
    pollInterval: timeoutMs != null && timeoutMs > 0
        ? Duration(milliseconds: timeoutMs.clamp(1000, 60000))
        : null,
  );
}

/// Extracts the unfiltered "Live chat" (all messages) continuation from the
/// live_chat popout HTML (`ytInitialData`).
String? parseAllChatContinuation(String html) {
  final m = RegExp(
    r'(?:var\s+ytInitialData\s*=|window\["ytInitialData"\]\s*=)\s*(\{.*?\});',
    dotAll: true,
  ).firstMatch(html);
  if (m == null) return null;
  try {
    final data = jsonDecode(m.group(1)!) as Map<String, dynamic>;
    Map? liveChat;
    void findLiveChat(dynamic node) {
      if (liveChat != null) return;
      if (node is Map) {
        final lc = node['liveChatRenderer'];
        if (lc is Map &&
            lc['header']?['liveChatHeaderRenderer']?['viewSelector'] != null) {
          liveChat = lc;
          return;
        }
        for (final v in node.values) {
          findLiveChat(v);
          if (liveChat != null) return;
        }
      } else if (node is List) {
        for (final v in node) {
          findLiveChat(v);
          if (liveChat != null) return;
        }
      }
    }

    findLiveChat(data);
    final lc = liveChat;
    if (lc == null) return null;
    final subs = _findSubMenuItems(lc);
    if (subs == null || subs.isEmpty) return null;
    Map? target;
    for (final s in subs) {
      if (s is Map && s['selected'] != true) {
        target = s;
        break;
      }
    }
    if (target == null && subs.last is Map) target = subs.last as Map;
    final cont = target?['continuation'];
    if (cont is Map) {
      final reload = cont['reloadContinuationData'];
      if (reload is Map) {
        final t = reload['continuation'];
        if (t is String && t.isNotEmpty) return t;
      }
      final cmd = cont['continuationCommand'];
      if (cmd is Map) {
        final t = cmd['token'];
        if (t is String && t.isNotEmpty) return t;
      }
    }
  } catch (_) {}
  return null;
}

List? _findSubMenuItems(dynamic node) {
  if (node is Map) {
    final v = node['subMenuItems'];
    if (v is List) return v;
    for (final x in node.values) {
      final r = _findSubMenuItems(x);
      if (r != null) return r;
    }
  } else if (node is List) {
    for (final x in node) {
      final r = _findSubMenuItems(x);
      if (r != null) return r;
    }
  }
  return null;
}

int? _timeoutFromMap(dynamic c) {
  if (c is! Map) return null;
  for (final key in const [
    'invalidationContinuationData',
    'timedContinuationData',
    'reloadContinuationData',
  ]) {
    final data = c[key];
    if (data is Map) {
      final t = data['timeoutMs'];
      if (t is num) return t.toInt();
      if (t is String) return int.tryParse(t);
    }
  }
  return null;
}

LiveChatMessage? _messageFromItem(Map item) {
  final text = item['liveChatTextMessageRenderer'];
  if (text is Map) {
    final runs = _parseRuns(text['message']);
    return LiveChatMessage(
      id: text['id']?.toString() ?? '',
      authorName: _fullRunsText(text['authorName']) ?? '',
      authorPhoto: _authorPhoto(text),
      text: runs.map((r) => r.text).join(),
      runs: runs,
      authorChannelId: text['authorExternalChannelId']?.toString() ?? '',
      timestampUsec: int.tryParse(text['timestampUsec']?.toString() ?? '') ?? 0,
    );
  }
  final paid = item['liveChatPaidMessageRenderer'];
  if (paid is Map) {
    final runs = _parseRuns(paid['message']);
    final amount = _fullRunsText(paid['purchaseAmountText']) ?? '';
    var message = runs.map((r) => r.text).join();
    if (amount.isNotEmpty) {
      message = message.isNotEmpty ? '$message · $amount' : amount;
    }
    return LiveChatMessage(
      id: paid['id']?.toString() ?? '',
      authorName: _fullRunsText(paid['authorName']) ?? '',
      authorPhoto: _authorPhoto(paid),
      text: message,
      runs: runs,
      authorChannelId: paid['authorExternalChannelId']?.toString() ?? '',
      timestampUsec: int.tryParse(paid['timestampUsec']?.toString() ?? '') ?? 0,
      isSuperChat: true,
    );
  }
  final member = item['liveChatMembershipItemRenderer'];
  if (member is Map) {
    final runs = _parseRuns(member['message'] ?? member['headerSubtext']);
    final message = runs.map((r) => r.text).join();
    return LiveChatMessage(
      id: member['id']?.toString() ?? '',
      authorName: _fullRunsText(member['authorName']) ?? '',
      authorPhoto: _authorPhoto(member),
      text: message,
      runs: runs,
      authorChannelId: member['authorExternalChannelId']?.toString() ?? '',
      timestampUsec:
          int.tryParse(member['timestampUsec']?.toString() ?? '') ?? 0,
      isMembership: true,
    );
  }
  return null;
}

List<LiveChatRun> _parseRuns(dynamic obj) {
  final out = <LiveChatRun>[];
  if (obj is! Map) return out;
  final simple = obj['simpleText'];
  if (simple is String && simple.isNotEmpty) {
    out.add(LiveChatRun(text: simple));
    return out;
  }
  final runs = obj['runs'];
  if (runs is! List) return out;
  for (final r in runs) {
    if (r is! Map) continue;
    final text = r['text'];
    if (text is String && text.isNotEmpty) {
      out.add(LiveChatRun(text: text));
      continue;
    }
    final emoji = r['emoji'];
    if (emoji is Map) {
      out.add(_emojiRun(emoji));
    }
  }
  return out;
}

LiveChatRun _emojiRun(Map emoji) {
  final emojiId = emoji['emojiId']?.toString() ?? '';
  final shortcuts = emoji['shortcuts'];
  final shortcut = shortcuts is List && shortcuts.isNotEmpty
      ? shortcuts.first.toString()
      : '';
  final isCustom = emoji['isCustomEmoji'] == true || emojiId.contains('/');
  if (isCustom) {
    String url = '';
    final image = emoji['image'];
    if (image is Map && image['thumbnails'] is List) {
      final list = image['thumbnails'] as List;
      if (list.isNotEmpty && list.last is Map) {
        url = normalizeHttpUrl(
          (list.last as Map)['url']?.toString() ?? '',
        );
      }
    }
    return LiveChatRun(
      text: url.isEmpty ? shortcut : '',
      emojiUrl: url.isEmpty ? null : url,
      isCustomEmoji: true,
    );
  }
  var glyph = emojiId.isNotEmpty ? emojiId : shortcut;
  if (glyph.isNotEmpty &&
      glyph.runes.length == 1 &&
      glyph.runes.first < 0x1F000) {
    // Text-presentation BMP emoji (e.g. U+2764 heart) need VS16 to render
    // as a color emoji on Android/iOS.
    glyph = '$glyph\uFE0F';
  }
  return LiveChatRun(text: glyph);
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
