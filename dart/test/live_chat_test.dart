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
    expect(m.runs.map((r) => r.text).join(), 'hi 🇺🇸');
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

  test('emoji runs preserve Unicode glyph and custom channel image', () {
    final page = parseLiveChatPage({
      'continuationContents': {
        'liveChatContinuation': {
          'continuations': [
            {
              'invalidationContinuationData': {'continuation': 'NEXT'},
            },
          ],
          'actions': [
            {
              'addChatItemAction': {
                'item': {
                  'liveChatTextMessageRenderer': {
                    'id': 'emoji1',
                    'authorName': {'simpleText': '@a'},
                    'message': {
                      'runs': [
                        {'text': 'love '},
                        {
                          'emoji': {
                            'emojiId': '❤',
                            'shortcuts': [':red_heart:', '<3'],
                            'image': {
                              'thumbnails': [
                                {'url': 'https://x/heart.png'},
                              ],
                            },
                          },
                        },
                        {'text': ' '},
                        {
                          'emoji': {
                            'emojiId': 'UCchannel/card-red-penalty',
                            'shortcuts': [':card-red-penalty:'],
                            'isCustomEmoji': true,
                            'image': {
                              'thumbnails': [
                                {'url': '//yt3.ggpht.com/card=w24'},
                                {'url': '//yt3.ggpht.com/card=w48'},
                              ],
                            },
                          },
                        },
                      ],
                    },
                  },
                },
              },
            },
          ],
        },
      },
    });
    final m = page.messages.single;
    expect(m.text, contains('❤'));
    expect(m.text, isNot(contains(':red_heart:')));
    expect(m.runs, hasLength(4));
    expect(m.runs[1].text, '❤\uFE0F');
    expect(m.runs[1].emojiUrl, isNull);
    expect(m.runs[3].isCustomEmoji, isTrue);
    expect(m.runs[3].emojiUrl, 'https://yt3.ggpht.com/card=w48');
  });

  test('ended broadcast with chat replay is not treated as live', () {
    final start = parseLiveChatStart({
      'liveChatRenderer': {
        'continuations': [
          {
            'reloadContinuationData': {'continuation': 'REPLAY'},
          },
        ],
      },
      'videoPrimaryInfoRenderer': {
        'title': {
          'runs': [
            {'text': 'Past'}
          ]
        },
        'viewCount': {
          'videoViewCountRenderer': {
            'viewCount': {'simpleText': '218 975 просмотров'},
            'originalViewCount': '0',
          },
        },
      },
    });
    expect(start.continuation, 'REPLAY');
    expect(start.isLive, isFalse);
    expect(start.statusKnown, isTrue);
  });

  test('poll parses YouTube timeoutMs into pollInterval', () {
    final page = parseLiveChatPage({
      'continuationContents': {
        'liveChatContinuation': {
          'continuations': [
            {
              'invalidationContinuationData': {
                'continuation': 'NEXT',
                'timeoutMs': 5000,
              },
            },
          ],
          'actions': [],
        },
      },
    });
    expect(page.pollInterval, const Duration(seconds: 5));
    expect(page.continuation, 'NEXT');
  });

  test('popout HTML parser picks Live chat (all messages) token', () {
    final html = '<script>window["ytInitialData"] = '
        '{"contents":{"liveChatRenderer":{"header":{"liveChatHeaderRenderer":'
        '{"viewSelector":{"sortFilterSubMenuRenderer":{"subMenuItems":['
        '{"title":"Top chat","selected":true,"continuation":{"reloadContinuationData":{"continuation":"TOP_TOK"}}},'
        '{"title":"Live chat","selected":false,"continuation":{"reloadContinuationData":{"continuation":"ALL_TOK"}}}'
        ']}}}}}}};</script>';
    expect(parseAllChatContinuation(html), 'ALL_TOK');
  });

  test('LiveChatClient.start prefers all-messages popout continuation',
      () async {
    final mock = MockClient((req) async {
      if (req.method == 'GET' && req.url.path.endsWith('/live_chat')) {
        return http.Response(
          '<script>window["ytInitialData"] = '
          '{"contents":{"liveChatRenderer":{"header":{"liveChatHeaderRenderer":'
          '{"viewSelector":{"sortFilterSubMenuRenderer":{"subMenuItems":['
          '{"title":"Top chat","selected":true,"continuation":{"reloadContinuationData":{"continuation":"TOP_TOK"}}},'
          '{"title":"Live chat","selected":false,"continuation":{"reloadContinuationData":{"continuation":"ALL_TOK"}}}'
          ']}}}}}}};</script>',
          200,
        );
      }
      return http.Response(
        jsonEncode({
          'videoPrimaryInfoRenderer': {
            'title': {
              'runs': [
                {'text': 'Live'}
              ]
            },
            'viewCount': {
              'videoViewCountRenderer': {
                'isLive': true,
                'originalViewCount': '777',
              },
            },
          },
          'liveChatRenderer': {
            'continuations': [
              {
                'reloadContinuationData': {'continuation': 'TOP_TOK'},
              },
            ],
          },
        }),
        200,
      );
    });
    final client = LiveChatClient(hl: 'en', gl: 'US', httpClient: mock);
    final start = await client.start('live1', allMessages: true);
    expect(start.isLive, isTrue);
    expect(start.continuation, 'ALL_TOK');
    expect(start.viewerCount, 777);

    final top = await client.start('live1');
    expect(top.continuation, 'TOP_TOK');
  });

  test('paid and membership messages keep priority flags', () {
    final page = parseLiveChatPage({
      'continuationContents': {
        'liveChatContinuation': {
          'continuations': [
            {
              'invalidationContinuationData': {'continuation': 'NEXT'},
            },
          ],
          'actions': [
            {
              'addChatItemAction': {
                'item': {
                  'liveChatPaidMessageRenderer': {
                    'id': 'sc1',
                    'authorName': {'simpleText': '@rich'},
                    'message': {'simpleText': 'super'},
                    'purchaseAmountText': {'simpleText': '\$5.00'},
                  },
                },
              },
            },
            {
              'addChatItemAction': {
                'item': {
                  'liveChatMembershipItemRenderer': {
                    'id': 'mem1',
                    'authorName': {'simpleText': '@member'},
                    'headerSubtext': {'simpleText': 'New member'},
                  },
                },
              },
            },
          ],
        },
      },
    });
    expect(page.messages, hasLength(2));
    expect(page.messages[0].isSuperChat, isTrue);
    expect(page.messages[0].isPriority, isTrue);
    expect(page.messages[1].isMembership, isTrue);
    expect(page.messages[1].isPriority, isTrue);
  });
}
