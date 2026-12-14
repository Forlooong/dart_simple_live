import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_core/src/common/http_client.dart';
import 'package:simple_live_core/src/common/playback_response.dart';
import 'package:simple_live_core/src/model/tars/get_cdn_token_ex_req.dart';
import 'package:simple_live_core/src/model/tars/get_cdn_token_ex_resp.dart';
import 'package:tars_dart/tars/net/base_tars_http.dart';
import 'package:test/test.dart';

class _Adapter implements HttpClientAdapter {
  Future<ResponseBody> Function(RequestOptions) respond;
  _Adapter(this.respond);
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? stream,
    Future<void>? cancelFuture,
  ) => respond(options);
  @override
  void close({bool force = false}) {}
}

class _Bilibili extends BiliBiliSite {
  @override
  Future<Map<String, String>> getHeader() async => {};

  @override
  Future<Map<String, String>> getWbiSign(String url) async => {};
}

class _Huya extends HuyaSite {
  final requests = <String>[];

  @override
  Future<String> getCndTokenInfoEx(String stream) async {
    requests.add(stream);
    return 'test=1';
  }
}

LiveRoomDetail room([dynamic data]) => LiveRoomDetail(
  roomId: '1',
  title: '',
  cover: '',
  userName: '',
  userAvatar: '',
  online: 0,
  status: true,
  url: '',
  data: data,
);

ResponseBody response(dynamic data, [int status = 200]) =>
    ResponseBody.fromString(
      jsonEncode(data),
      status,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );

Matcher failure(CoreErrorKind kind) =>
    isA<CoreError>().having((error) => error.kind, 'kind', kind);

void main() {
  late Dio original;
  late HttpClient client;
  late dynamic body;
  late int status;
  setUp(() {
    original = HttpClient.instance.dio;
    client = HttpClient();
    status = 200;
    body = {};
    client.dio.httpClientAdapter = _Adapter(
      (_) async => response(body, status),
    );
    HttpClient.instance.dio = client.dio;
    CoreLog.enableLog = false;
  });
  tearDown(() {
    HttpClient.instance.dio = original;
    client.dio.close(force: true);
    CoreLog.enableLog = true;
    CoreLog.onPrintLog = null;
    CoreLog.requestLogType = RequestLogType.short;
  });

  test('line labels never guess HLS or disclose signed URLs', () {
    expect(
      PlaybackSource.lineLabel(0, 'https://cdn.test/live.M3U8?q=backup.flv'),
      '线路1 · HLS',
    );
    expect(
      PlaybackSource.lineLabel(1, 'https://cdn.test/play.FLV?key=private'),
      '线路2 · FLV',
    );
    expect(
      PlaybackSource.lineLabel(2, 'https://cdn.test/stream?file=x.flv'),
      '线路3',
    );
  });

  test(
    'playback diagnostics do not stringify source payloads or credentials',
    () {
      const secret = 'PRIVATE_CANARY';
      final urls = LivePlayUrl(
        urls: ['https://cdn.test/live?signature=$secret'],
        headers: {'Cookie': secret},
      );
      final quality = LivePlayQuality(quality: 'high', data: {'token': secret});
      final detail = LiveRoomDetail(
        roomId: '1',
        title: '',
        cover: '',
        userName: '',
        userAvatar: '',
        online: 0,
        status: true,
        url: 'https://example.test/?token=$secret',
        data: secret,
        danmakuData: {'cookie': secret},
      );
      final biliChat = BiliBiliDanmakuArgs(
        roomId: 1,
        token: secret,
        serverHost: '',
        buvid: secret,
        uid: 1,
        cookie: secret,
      );
      final douyinChat = DouyinDanmakuArgs(
        roomId: '1',
        userId: '1',
        webRid: '1',
        cookie: secret,
      );
      for (final value in [urls, quality, detail, biliChat, douyinChat]) {
        expect(value.toString(), isNot(contains(secret)));
      }
      expect(urls.urls.single, contains(secret));
      expect(urls.headers?['Cookie'], secret);
    },
  );

  test(
    'HTTP failures retain safe timeout, cancellation, auth and rate types',
    () async {
      for (final entry in {
        401: CoreErrorKind.authRequired,
        403: CoreErrorKind.authRequired,
        429: CoreErrorKind.rateLimited,
        500: CoreErrorKind.transport,
      }.entries) {
        status = entry.key;
        await expectLater(
          client.getJson('https://example.test'),
          throwsA(failure(entry.value)),
        );
      }
      for (final type in [
        DioExceptionType.connectionTimeout,
        DioExceptionType.receiveTimeout,
        DioExceptionType.sendTimeout,
        DioExceptionType.cancel,
        DioExceptionType.connectionError,
      ]) {
        client.dio.httpClientAdapter = _Adapter(
          (options) async => throw DioException(
            requestOptions: options,
            type: type,
            message: 'PRIVATE_CANARY',
          ),
        );
        await expectLater(
          client.getJson('https://example.test'),
          throwsA(
            isA<CoreError>()
                .having(
                  (error) => error.kind,
                  'kind',
                  type == DioExceptionType.cancel
                      ? CoreErrorKind.cancelled
                      : type == DioExceptionType.connectionError
                      ? CoreErrorKind.transport
                      : CoreErrorKind.timeout,
                )
                .having(
                  (error) => error.toString(),
                  'safe message',
                  isNot(contains('PRIVATE_CANARY')),
                ),
          ),
        );
      }
      client.dio.httpClientAdapter = _Adapter(
        (_) async => ResponseBody.fromString(
          '{bad',
          200,
          headers: {
            Headers.contentTypeHeader: ['application/json'],
          },
        ),
      );
      await expectLater(
        client.getJson('https://example.test'),
        throwsA(failure(CoreErrorKind.schemaChanged)),
      );
    },
  );

  test(
    'all logging modes exclude credentials, raw errors and payloads',
    () async {
      final logs = <String>[];
      CoreLog.enableLog = true;
      CoreLog.onPrintLog = (_, value) => logs.add(value);
      for (final mode in RequestLogType.values) {
        CoreLog.requestLogType = mode;
        for (final code in [200, 403]) {
          status = code;
          body = {'cookie': 'PRIVATE_CANARY'};
          try {
            await client.postJson(
              'https://example.test/PRIVATE_CANARY?token=PRIVATE_CANARY',
              data: {'password': 'PRIVATE_CANARY'},
              header: {
                'Cookie': 'PRIVATE_CANARY',
                'Authorization': 'PRIVATE_CANARY',
              },
            );
          } on CoreError {
            /* Expected HTTP error. */
          }
        }
      }
      CoreLog.error(const FormatException('PRIVATE_CANARY'));
      expect(logs, isNotEmpty);
      expect(logs.join('\n'), isNot(contains('PRIVATE_CANARY')));
      final previous = logs.length;
      CoreLog.requestLogType = RequestLogType.none;
      await expectLater(
        client.getJson('https://example.test'),
        throwsA(isA<CoreError>()),
      );
      expect(logs.length, previous);
    },
  );

  test(
    'TARS timeout has explicit units and deadline cancels a stalled server',
    () async {
      final server = await io.HttpServer.bind(
        io.InternetAddress.loopbackIPv4,
        0,
      );
      final received = Completer<void>();
      server.listen((request) async {
        await request.drain<void>();
        if (!received.isCompleted) received.complete();
        // Deliberately never return a TARS response.
      });
      final tars = BaseTarsHttp('http://127.0.0.1:${server.port}', 'liveui');
      expect(tars.dio.options.connectTimeout, const Duration(seconds: 20));
      expect(tars.dio.options.sendTimeout, const Duration(seconds: 20));
      expect(tars.dio.options.receiveTimeout, const Duration(seconds: 20));
      final context = RequestContext(
        timeout: const Duration(milliseconds: 150),
      );
      try {
        final request = context.run(
          () => tars.tupRequest(
            'getCdnTokenInfoEx',
            GetCdnTokenExReq(),
            GetCdnTokenExResp(),
            cancelToken: context.cancelToken,
          ),
        );
        await expectLater(request, throwsA(failure(CoreErrorKind.timeout)));
        expect(received.isCompleted, isTrue);
        expect(context.cancelToken.isCancelled, isTrue);
      } finally {
        tars.dio.close(force: true);
        await server.close(force: true);
      }
    },
  );

  test(
    'explicit cancellation reaches HTTP and excludes late success',
    () async {
      final entered = Completer<void>();
      final release = Completer<ResponseBody>();
      client.dio.httpClientAdapter = _Adapter((_) {
        entered.complete();
        return release.future;
      });
      final context = RequestContext();
      final pending = context.run(() => client.getJson('https://example.test'));
      final assertion = expectLater(
        pending,
        throwsA(failure(CoreErrorKind.cancelled)),
      );
      await entered.future;
      context.cancel();
      release.complete(response({'ok': true}));
      await assertion;
      expect(context.isCancelled, isTrue);
    },
  );

  test(
    'room polling cancels the Bilibili fingerprint request at its own deadline',
    () async {
      final started = Completer<RequestOptions>();
      final release = Completer<ResponseBody>();
      client.dio.httpClientAdapter = _Adapter((options) {
        started.complete(options);
        return release.future;
      });
      final context = RequestContext(
        timeout: const Duration(milliseconds: 200),
      );
      final polling = context.run(
        () => BiliBiliSite().getLiveStatus(roomId: '1'),
      );
      final assertion = expectLater(
        polling,
        throwsA(failure(CoreErrorKind.timeout)),
      );
      final request = await started.future;
      expect(request.uri.path, '/x/frontend/finger/spi');
      expect(request.cancelToken, same(context.cancelToken));
      await assertion;
      expect(request.cancelToken!.isCancelled, isTrue);
      release.complete(
        response({
          'data': {'b_3': 'synthetic'},
        }),
      );
    },
  );

  test(
    'a stalled non-HTTP operation cannot outlive a request deadline',
    () async {
      final context = RequestContext(timeout: const Duration(milliseconds: 35));
      final pending = Completer<String>();
      await expectLater(
        context
            .run(() => pending.future)
            .timeout(const Duration(milliseconds: 400)),
        throwsA(failure(CoreErrorKind.timeout)),
      );
      pending.completeError(StateError('late callback'));
    },
  );

  test(
    'a stalled backup cannot discard a working line or cancel its parent',
    () async {
      final context = RequestContext(
        timeout: const Duration(milliseconds: 500),
      );
      final pending = Completer<String>();
      RequestContext? backup;
      final urls = await context
          .run(
            () => collectPlaybackUrls([1, 2], (i) async {
              if (i == 1) {
                backup = RequestContext.current;
                return pending.future;
              }
              return 'https://working.test/live';
            }, 'fixture'),
          )
          .timeout(const Duration(seconds: 1));
      expect(urls, ['https://working.test/live']);
      expect(backup?.isCancelled, isTrue);
      expect(context.isCancelled, isFalse);
      pending.complete('https://late.test/live');
      await Future<void>.delayed(Duration.zero);
      expect(urls, ['https://working.test/live']);
    },
  );

  test('parent cancellation wins even after the first line resolves', () async {
    final context = RequestContext();
    final pending = Completer<String>();
    final lines = context.run(
      () => collectPlaybackUrls([1, 2], (i) async {
        if (i == 2) return pending.future;
        return 'https://working.test/live';
      }, 'fixture'),
    );
    await Future<void>.delayed(Duration.zero);
    context.cancel();
    await expectLater(
      lines.timeout(const Duration(milliseconds: 400)),
      throwsA(failure(CoreErrorKind.cancelled)),
    );
    pending.completeError(StateError('late callback'));
  });

  test('CDN access errors keep their actionable classification', () async {
    for (final kind in [
      CoreErrorKind.authRequired,
      CoreErrorKind.rateLimited,
    ]) {
      await expectLater(
        collectPlaybackUrls(
          [1, 2],
          (_) async => throw CoreError('denied', kind: kind),
          'fixture',
        ),
        throwsA(failure(kind)),
      );
    }
  });

  test(
    'CDN collection isolates failure, bounds concurrency, preserves order and deduplicates',
    () async {
      var active = 0;
      var peak = 0;
      final urls = await collectPlaybackUrls<int>([0, 1, 2, 3], (index) async {
        active++;
        if (active > peak) peak = active;
        await Future<void>.delayed(Duration(milliseconds: index == 0 ? 15 : 1));
        active--;
        if (index == 1) {
          throw CoreError('failed', kind: CoreErrorKind.transport);
        }
        return 'https://cdn.test/${index == 3 ? 2 : index}';
      }, 'fixture');
      expect(peak, 2);
      expect(urls, ['https://cdn.test/0', 'https://cdn.test/2']);
      await expectLater(
        collectPlaybackUrls(
          [1, 2],
          (_) async => throw CoreError('failed', kind: CoreErrorKind.transport),
          'fixture',
        ),
        throwsA(failure(CoreErrorKind.noPlayableSource)),
      );
      expect(
        await collectPlaybackUrls([1, 2], (i) async {
          if (i == 1) throw CoreError('failed');
          return 'https://cdn.test/2';
        }, 'fixture'),
        ['https://cdn.test/2'],
      );
    },
  );

  test(
    'Bilibili playback validates shapes and stably partitions host CDN groups',
    () async {
      final site = _Bilibili();
      Map fixture(List<String> hosts) => {
        'code': 0,
        'data': {
          'live_status': 1,
          'playurl_info': {
            'playurl': {
              'g_qn_desc': [
                {'qn': 10000, 'desc': '原画'},
              ],
              'stream': [
                {
                  'format': [
                    {
                      'codec': [
                        {
                          'accept_qn': [10000],
                          'base_url': '/live',
                          'url_info': hosts
                              .map(
                                (host) => {
                                  'host': host,
                                  'extra': '?token=mcdn',
                                },
                              )
                              .toList(),
                        },
                      ],
                    },
                  ],
                },
              ],
            },
          },
        },
      };
      for (final hosts in <List<String>>[
        ['https://a.test', 'https://b.test'],
        ['https://mcdn1.test', 'https://mcdn2.test'],
        [
          'https://mcdn1.test',
          'https://a.test',
          'https://mcdn2.test',
          'https://a.test',
        ],
      ]) {
        body = fixture(hosts);
        final expected = [
          ...hosts.where((h) => !Uri.parse(h).host.contains('mcdn')),
          ...hosts.where((h) => Uri.parse(h).host.contains('mcdn')),
        ];
        final quality = (await site.getPlayQualites(detail: room())).single;
        expect(quality.data, 10000);
        expect(quality.id, '10000');
        expect(
          (await site.getPlayUrls(
            detail: room(),
            quality: LivePlayQuality(quality: '', data: 10000),
          )).urls,
          expected.toSet().map((host) => '$host/live?token=mcdn').toList(),
        );
      }
      for (final entry in <(dynamic, CoreErrorKind)>[
        ({'code': -101}, CoreErrorKind.authRequired),
        ({'code': -412}, CoreErrorKind.rateLimited),
        (
          {
            'code': 0,
            'data': {'live_status': 0},
          },
          CoreErrorKind.offline,
        ),
        (
          {
            'code': 0,
            'data': {'playurl_info': null},
          },
          CoreErrorKind.noPlayableSource,
        ),
        (
          {
            'code': 0,
            'data': {
              'playurl_info': {
                'playurl': {'stream': [], 'g_qn_desc': []},
              },
            },
          },
          CoreErrorKind.noPlayableSource,
        ),
        (
          {
            'code': 0,
            'data': {
              'playurl_info': {
                'playurl': {'stream': null, 'g_qn_desc': []},
              },
            },
          },
          CoreErrorKind.schemaChanged,
        ),
      ]) {
        body = entry.$1;
        await expectLater(
          site.getPlayQualites(detail: room()),
          throwsA(failure(entry.$2)),
        );
      }
    },
  );

  test(
    'Douyu rejects business errors and invalid URL fields before composition',
    () async {
      final site = DouyuSite();
      body = {
        'error': 0,
        'data': {
          'rtmp_url': 'https://cdn.test',
          'rtmp_live': 'live?x=1&amp;y=2',
        },
      };
      expect(
        await site.getPlayUrl('1', '', 0, 'cdn'),
        'https://cdn.test/live?x=1&y=2',
      );
      for (final entry in <(dynamic, CoreErrorKind)>[
        ({'error': 403}, CoreErrorKind.authRequired),
        (
          {
            'error': 0,
            'data': {'rtmp_url': null},
          },
          CoreErrorKind.schemaChanged,
        ),
        (
          {
            'error': 0,
            'data': {'rtmp_url': 'file:///tmp', 'rtmp_live': 'live'},
          },
          CoreErrorKind.schemaChanged,
        ),
      ]) {
        body = entry.$1;
        await expectLater(
          site.getPlayUrl('1', '', 0, 'cdn'),
          throwsA(failure(entry.$2)),
        );
      }
    },
  );

  test(
    'Douyin headers are independent snapshots and prefer user credentials',
    () async {
      final site = DouyinSite()..cookie = 'first';
      final first = await site.getRequestHeaders();
      site.cookie = 'second';
      final second = await site.getRequestHeaders();
      expect(first['cookie'], 'first');
      expect(second['cookie'], 'second');
      first['cookie'] = 'mutated';
      expect((await site.getRequestHeaders())['cookie'], 'second');
    },
  );

  test(
    'Bilibili keeps good lines alongside bad siblings and duplicate rates',
    () async {
      final site = _Bilibili();
      body = {
        'code': 0,
        'data': {
          'live_status': 1,
          'playurl_info': {
            'playurl': {
              'g_qn_desc': [
                {'qn': 10000, 'desc': '原画'},
                {'qn': 400, 'desc': '蓝光'},
              ],
              'stream': [
                {
                  'format': [
                    {
                      'codec': [
                        {
                          'accept_qn': [10000, 10000, 400],
                          'base_url': '/live',
                          'url_info': [
                            {'host': 'file:///local', 'extra': ''},
                            {'host': 'https://ok.test', 'extra': '?auth=1'},
                            {'host': 'https://ok.test', 'extra': '?auth=1'},
                            null,
                          ],
                        },
                        {'base_url': null, 'url_info': []},
                      ],
                    },
                  ],
                },
              ],
            },
          },
        },
      };
      final qualities = await site.getPlayQualites(detail: room());
      expect(qualities.map((q) => q.id), ['10000', '400']);
      final source = await site.getPlayUrls(
        detail: room(),
        quality: qualities.first,
      );
      expect(source.urls, ['https://ok.test/live?auth=1']);
      expect(source.headers?['referer'], 'https://live.bilibili.com');
    },
  );

  test(
    'room listeners do not inherit the short-lived source deadline',
    () async {
      final site = DouyinSite();
      RequestContext? transport;
      client.dio.httpClientAdapter = _Adapter((options) async {
        transport = RequestContext.current;
        return response({
          'data': {
            'room': {
              'status': 2,
              'stream_url': {
                'flv_pull_url': {'HD1': 'https://cdn.test/live.flv'},
              },
            },
          },
        });
      });
      final listenerContexts = <RequestContext?>[];
      final session = PlaybackSession(
        site: () => site,
        roomId: () => '7711164227318254351',
        closed: () => false,
        qualityLevel: () async => 2,
        diagnostics: PlaybackDiagnostics(),
        onRoom: (_, _) async {
          await Future<void>.value();
          listenerContexts.add(RequestContext.current);
        },
        onSelection: (_) {},
        open: () async {},
        stop: () async {},
        onFailure: (message, {required initial}) => fail(message),
      );
      addTearDown(session.invalidate);
      await session.refresh();
      expect(session.source, isNotNull);
      expect(transport, isNotNull);
      expect(listenerContexts, [null]);
    },
  );

  test(
    'room restriction codes survive HTTP success without another request',
    () async {
      for (final entry in [
        (-412, CoreErrorKind.rateLimited),
        (-101, CoreErrorKind.authRequired),
      ]) {
        var requests = 0;
        client.dio.httpClientAdapter = _Adapter((_) async {
          requests++;
          return response({'code': entry.$1, 'data': null});
        });
        await expectLater(
          _Bilibili().getPlaybackDetail(roomId: '1'),
          throwsA(failure(entry.$2)),
        );
        expect(requests, 1);
      }
    },
  );

  test(
    'Douyin HTTP 403 and 429 stop without HTML or cookie fallback',
    () async {
      for (final entry in [
        (403, CoreErrorKind.authRequired),
        (429, CoreErrorKind.rateLimited),
      ]) {
        final requests = <String>[];
        client.dio.httpClientAdapter = _Adapter((options) async {
          requests.add(options.uri.path);
          return response({}, entry.$1);
        });
        await expectLater(
          DouyinSite().getPlaybackDetail(roomId: '12345'),
          throwsA(failure(entry.$2)),
        );
        expect(requests, ['/webcast/room/web/enter/']);
      }
    },
  );

  test('Bilibili optional metadata can be missing or empty arrays', () async {
    body = {
      'code': 0,
      'data': {
        'room_info': {
          'live_status': 1,
          'room_id': '1',
          'online': [],
          'live_start_time': '1700000000000',
        },
        'anchor_info': [],
      },
    };
    final detail = await _Bilibili().getPlaybackDetail(roomId: '1');
    expect(detail.status, isTrue);
    expect(detail.online, 0);
    expect(detail.userAvatar, isEmpty);
    expect(detail.showTime, '1700000000');
  });

  test('a failed Bilibili chat endpoint cannot block the video', () async {
    client.dio.httpClientAdapter = _Adapter((options) async {
      if (options.path.endsWith('getDanmuInfo')) return response({}, 503);
      return response({
        'code': 0,
        'data': {
          'room_info': {'live_status': 1, 'room_id': 1},
          'anchor_info': {
            'base_info': {'uname': 'anchor', 'face': ''},
          },
        },
      });
    });
    final detail = await _Bilibili().getRoomDetail(roomId: '1');
    expect(detail.status, isTrue);
    expect(detail.danmakuData, isNull);
  });

  test('Douyu does not request time or signing for an offline room', () async {
    final paths = <String>[];
    client.dio.httpClientAdapter = _Adapter((options) async {
      paths.add(options.uri.path);
      return response({
        'room': {
          'room_id': 1,
          'show_status': 2,
          'owner_name': 'anchor',
          'room_biz_all': [],
        },
      });
    });
    final detail = await DouyuSite().getRoomDetail(roomId: '1');
    expect(detail.status || detail.isRecord, isFalse);
    expect(paths, ['/betard/1']);
  });

  test('invalid Douyu room structure remains an error, not offline', () async {
    body = {'room': []};
    await expectLater(
      DouyuSite().getPlaybackDetail(roomId: '1'),
      throwsA(failure(CoreErrorKind.schemaChanged)),
    );
  });

  test('Douyu requests each usable CDN once, fallback last', () async {
    body = {
      'error': 0,
      'data': {
        'cdnsWithName': [
          {'cdn': 'scdn'},
          {'cdn': 'a'},
          {'cdn': ''},
          {'cdn': 'b'},
          {'cdn': 'a'},
        ],
        'multirates': [
          {'rate': 0, 'name': '原画'},
          {'rate': 0, 'name': '原画'},
          {'rate': null, 'name': '无效'},
        ],
      },
    };
    final quality = (await DouyuSite().getPlayQualites(
      detail: room('test'),
    )).single;
    expect((quality.data as DouyuPlayData).cdns, ['a', 'b', 'scdn']);
  });

  test(
    'Huya requests one token per stream name within one selection only',
    () async {
      final site = _Huya();
      HuyaLineModel line(String host, String stream) => HuyaLineModel(
        line: 'https://$host',
        lineType: HuyaLineType.flv,
        flvAntiCode: '',
        hlsAntiCode: '',
        streamName: stream,
        cdnType: host,
        presenterUid: 1,
      );
      final detail = room(
        HuyaUrlDataModel(
          bitRates: [],
          lines: [
            line('a.test', 's'),
            line('b.test', 's'),
            line('c.test', 'other'),
          ],
          url: '',
          uid: '1',
        ),
      );
      final quality = (await site.getPlayQualites(detail: detail)).first;
      final first = await site.getPlayUrls(detail: detail, quality: quality);
      expect(first.urls.map((url) => Uri.parse(url).host), [
        'a.test',
        'b.test',
        'c.test',
      ]);
      expect(site.requests, ['s', 'other']);
      await site.getPlayUrls(detail: detail, quality: quality);
      expect(site.requests, ['s', 'other', 's', 'other']);
    },
  );

  test(
    'Douyin reflow keeps a live stream with no optional owner photos',
    () async {
      body = {
        'data': {
          'room': {
            'status': 2,
            'owner': {'web_rid': '1234', 'nickname': '主播'},
            'cover': {'url_list': []},
            'live_start_time': '1700000000000',
            'user_count': '892',
            'stream_url': {
              'flv_pull_url': {'HD1': 'https://cdn.test/live'},
            },
          },
        },
      };
      final site = DouyinSite();
      final detail = await site.getRoomDetail(roomId: '7711164227318254351');
      expect(detail.status, isTrue);
      expect(detail.roomId, '1234');
      expect(detail.userAvatar, isEmpty);
      expect(detail.cover, isEmpty);
      expect(detail.online, 892);
      expect(detail.showTime, '1700000000');
      expect(
        (detail.danmakuData as DouyinDanmakuArgs).roomId,
        '7711164227318254351',
      );
      expect((await site.getPlayQualites(detail: detail)), isNotEmpty);
    },
  );

  test(
    'Douyin supplemental start time belongs to the playing broadcast',
    () async {
      const broadcast = '7711164227318254351';
      final roomData = <String, dynamic>{
        'status': 2,
        'id_str': broadcast,
        'owner': {'web_rid': '1234'},
      };
      body = {
        'data': {'room': roomData},
      };
      final site = DouyinSite();
      final detail = await site.getRoomDetail(roomId: broadcast);
      expect(detail.showTime, isNull);
      final requests = <String>[];
      client.dio.httpClientAdapter = _Adapter((options) async {
        requests.add(options.queryParameters['room_id'].toString());
        return response(body);
      });
      roomData['start_time'] = 1700000000000;
      expect(await site.resolveLiveStartTime(detail), '1700000000');
      roomData['id_str'] = '7711164227318254352';
      expect(await site.resolveLiveStartTime(detail), isNull);
      roomData['id_str'] = broadcast;
      roomData['status'] = 4;
      expect(await site.resolveLiveStartTime(detail), isNull);
      expect(requests, [broadcast, broadcast, broadcast]);
    },
  );

  test('start time rejects invalid values without rejecting a live room', () {
    for (final value in [null, '', -1, '0', 'abc', 9999999999999]) {
      expect(playbackStartSeconds(value), isNull);
    }
    expect(playbackStartSeconds(1700000000), '1700000000');
    expect(playbackStartSeconds('1700000000000'), '1700000000');
  });

  test(
    'Huya tolerates script whitespace, terminator and missing metadata',
    () async {
      final state = {
        'recommendations': [
          {'lChannelId': 987, 'lSubChannelId': 987, 'lPresenterUid': 987},
        ],
        'roomInfo': {
          'eLiveStatus': 2,
          'tLiveInfo': {
            'sRoomName': 'title',
            'iStartTime': 1700000000,
            'lYyid': '12345',
            'tLiveStreamInfo': {
              'vStreamInfo': {
                'value': [
                  {
                    'sFlvUrl': 'https://huya.test',
                    'sStreamName': 'room-1',
                    'lChannelId': '123',
                    'lSubChannelId': 456,
                    'lPresenterUid': '789',
                  },
                ],
              },
            },
          },
        },
      };
      final markup =
          '<script>window.HNF_GLOBAL_INIT=\n${jsonEncode(state)}; </script>';
      client.dio.httpClientAdapter = _Adapter(
        (_) async => ResponseBody.fromString(
          markup,
          200,
          headers: {
            Headers.contentTypeHeader: ['text/html'],
          },
        ),
      );
      final detail = await HuyaSite().getRoomDetail(roomId: '12345');
      expect(detail.status, isTrue);
      expect(detail.title, 'title');
      expect(detail.showTime, '1700000000');
      final chat = detail.danmakuData as HuyaDanmakuArgs;
      expect([chat.topSid, chat.subSid, chat.presenterUid], [123, 456, 789]);
      expect(
        (await HuyaSite().getRoomStatusSnapshot(roomId: '12345')).showTime,
        '1700000000',
      );
      expect(detail.userName, isEmpty);
      expect(detail.cover, isEmpty);
      expect(detail.userAvatar, isEmpty);
      expect(detail.notice, isEmpty);
      expect((detail.data as HuyaUrlDataModel).lines, hasLength(1));
    },
  );

  test('Huya optional fields do not suppress valid streams', () async {
    final data = {
      'roomInfo': {
        'eLiveStatus': 2,
        'tProfileInfo': [],
        'tLiveInfo': {
          'tLiveStreamInfo': {
            'vStreamInfo': {
              'value': [
                {'sFlvUrl': 'https://stream.test', 'sStreamName': 'room'},
              ],
            },
            'vBitRateInfo': [],
          },
        },
      },
      'roomProfile': [],
      'profileInfo': [],
      'topSid': '123',
      'subSid': '456',
    };
    final markup =
        '<script>window.HNF_GLOBAL_INIT=${jsonEncode(data)};</script>';
    client.dio.httpClientAdapter = _Adapter(
      (_) async => ResponseBody.fromString(markup, 200),
    );
    final detail = await HuyaSite().getPlaybackDetail(roomId: '12345');
    expect(detail.status, isTrue);
    expect((detail.data as HuyaUrlDataModel).lines, hasLength(1));
    expect((detail.danmakuData as HuyaDanmakuArgs).topSid, 123);
  });

  test('Huya invalid HTML is a schema error, never a false offline', () async {
    client.dio.httpClientAdapter = _Adapter(
      (_) async => ResponseBody.fromString('<html>missing</html>', 200),
    );
    await expectLater(
      HuyaSite().getRoomDetail(roomId: '12345'),
      throwsA(failure(CoreErrorKind.schemaChanged)),
    );
  });

  test(
    'Douyin can use a single legacy format or a backup if SDK data is bad',
    () async {
      final site = DouyinSite();
      for (final key in ['flv_pull_url', 'hls_pull_url_map']) {
        for (final sdk in [null, '', '{malformed']) {
          final detail = room({
            if (sdk != null)
              'live_core_sdk_data': {
                'pull_data': {
                  'options': {
                    'qualities': [
                      {'sdk_key': 'hd', 'name': '高清', 'level': 1},
                    ],
                  },
                  'stream_data': sdk,
                },
              },
            key: {'hd': 'https://ok.test/live', 'bad': 'file:///tmp/invalid'},
          });
          final quality = (await site.getPlayQualites(detail: detail)).single;
          expect(quality.id, 'hd');
          expect(
            (await site.getPlayUrls(detail: detail, quality: quality)).urls,
            ['https://ok.test/live'],
          );
        }
      }
    },
  );

  test('Douyin validates each SDK URL and keeps working backups', () async {
    final site = DouyinSite();
    final detail = room({
      'live_core_sdk_data': {
        'pull_data': {
          'options': {
            'qualities': [
              null,
              {'sdk_key': 'hd', 'level': 1, 'name': '高清'},
              {'sdk_key': 'origin', 'level': '2', 'name': '原画'},
            ],
          },
          'stream_data': jsonEncode({
            'data': {
              'origin': {
                'main': {
                  'flv': 'file:///tmp/local',
                  'hls': 'https://a.test/hls',
                },
                'backup': {
                  'hls': 'https://b.test/hls',
                  'flv': 'https://a.test/hls',
                },
              },
              'hd': {
                'main': {'flv': 'https://c.test/flv'},
              },
            },
          }),
        },
      },
    });
    final qualities = await site.getPlayQualites(detail: detail);
    expect(qualities.map((q) => q.id), ['origin', 'hd']);
    final source = await site.getPlayUrls(
      detail: detail,
      quality: qualities.first,
    );
    expect(source.urls, ['https://a.test/hls', 'https://b.test/hls']);
    await expectLater(
      site.getPlayUrls(
        detail: detail,
        quality: LivePlayQuality(
          quality: 'invalid',
          data: ['file:///tmp/not-a-stream'],
        ),
      ),
      throwsA(isA<CoreError>()),
    );
  });
}
