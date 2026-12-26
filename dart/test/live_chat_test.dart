import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:kmep/kmep.dart';

void main() {
  test('start parses viewer count and live chat continuation', () {
    final start = parseLiveChatStart({
      'contents': {
        'twoColumnWatchNextResults': {
          'results': {
            'results': {
              'contents': [
                {
                  'videoPrimaryInfoRenderer': {
                    'title': {
                      'runs': [
                        {'text': 'News Live'}
                      ]
                    },
                    'viewCount': {
                      'videoViewCountRenderer': {
                        'viewCount': {
                          'runs': [
                            {'text': 'Сейчас смотрят: '},
                            {'text': '755'},
                          ],
                        },
                        'isLive': true,
                        'originalViewCount': '755',
                      },
                    },
                  },
                },
                {
                  'videoSecondaryInfoRenderer': {
                    'owner': {
                      'videoOwnerRenderer': {
                        'title': {
                          'runs': [
                            {'text': 'CNN'}
                          ]
                        },
                      },
                    },
                  },
                },
              ],
            },
          },
          'conversationBar': {
            'liveChatRenderer': {
              'continuations': [
                {
                  'reloadContinuationData': {'continuation': 'INIT_TOKEN'},
                },
              ],
            },
          },
        },
      },
    });
    expect(start.isLive, isTrue);
    expect(start.continuation, 'INIT_TOKEN');
    expect(start.viewerCount, 755);
    expect(start.channelName, 'CNN');
  });

  test('poll parses text/emoji messages, skips placeholders, returns next', () {
    final page = parseLiveChatPage({
      'continuationContents': {
        'liveChatContinuation': {
          'continuations': [
            {
              'invalidationContinuationData': {
                'continuation': 'NEXT_TOKEN',
                'timeoutMs': 10000,
              },
            },
          ],
          'actions': [
            {
              'addChatItemAction': {
                'item': {
                  'liveChatTextMessageRenderer': {
                    'id': 'm1',
                    'authorName': {'simpleText': '@alice'},
                    'authorPhoto': {
                      'thumbnails': [
                        {'url': '//yt3.ggpht.com/a=s32'},
                      ],
                    },
                    'message': {
                      'runs': [
                        {'text': 'hi '},
                        {
                          'emoji': {
                            'emojiId': '🇺🇸',
                            'image': {
                              'thumbnails': [
                                {'url': 'https://x/y.png'},
                              ],
                            },
                          },
                        },
                      ],
                    },
                    'timestampUsec': '1798232199849826',
                    'authorExternalChannelId': 'UC1',
                  },
                },
              },
            },
            {
              'addChatItemAction': {
                'item': {
                  'liveChatPlaceholderItemRenderer': {'id': 'p1'},
                },
              },
            },
            {
              'addChatItemAction': {
                'item': {
                  'liveChatTextMessageRenderer': {
                    'id': 'm1',
                    'authorName': {'simpleText': '@dup'},
                    'message': {'simpleText': 'duplicate'},
                  },
                },
              },
            },
          ],
        },
      },
    });
    expect(page.messages, hasLength(1));
    final m = page.messages.single;
    expect(m.id, 'm1');
    expect(m.authorName, '@alice');
    expect(m.text, 'hi 🇺🇸');
    expect(m.authorPhoto, 'https://yt3.ggpht.com/a=s32');
    expect(m.timestampUsec, 1798232199849826);
    expect(page.continuation, 'NEXT_TOKEN');
    expect(page.ended, isFalse);
  });

  test('poll marks chat ended when no continuation remains', () {
    final page = parseLiveChatPage({
      'continuationContents': {
        'liveChatContinuation': {
          'actions': [],
        },
      },
    });
    expect(page.ended, isTrue);
    expect(page.continuation, isNull);
  });

  test('LiveChatClient uses WEB context + continuation', () async {
    final bodies = <Map<String, dynamic>>[];
    final mock = MockClient((req) async {
      if (req.url.path.endsWith('/next')) {
        bodies.add(jsonDecode(req.body) as Map<String, dynamic>);
        return http.Response(
          jsonEncode({
            'liveChatRenderer': {
              'continuations': [
                {
                  'reloadContinuationData': {'continuation': 'TOK'},
                },
              ],
            },
          }),
          200,
        );
      }
      bodies.add(jsonDecode(req.body) as Map<String, dynamic>);
      return http.Response(
        jsonEncode({
          'continuationContents': {
            'liveChatContinuation': {
              'continuations': [
                {
                  'invalidationContinuationData': {'continuation': 'NEXT'},
                },
              ],
              'actions': [],
            },
          },
        }),
        200,
      );
    });
    final client = LiveChatClient(hl: 'ru', gl: 'RU', httpClient: mock);
    final start = await client.start('GotlA1KKWoo');
    expect(start.continuation, 'TOK');
    final page = await client.poll(start.continuation!);
    expect(page.continuation, 'NEXT');
    expect((bodies[0]['context']['client'] as Map)['hl'], 'ru');
    expect((bodies[0]['context']['client'] as Map)['gl'], 'RU');
    expect(bodies[1]['continuation'], 'TOK');
  });
}
