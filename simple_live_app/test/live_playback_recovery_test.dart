import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:media_kit/media_kit.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/modules/live_room/live_room_controller.dart';
import 'package:simple_live_app/modules/live_room/player/player_controls.dart';
import 'package:simple_live_app/services/db_service.dart';
import 'package:simple_live_core/simple_live_core.dart';

class _Settings extends AppSettingsController {
  @override
  // ignore: must_call_super
  void onInit() {}
}

class _Site extends LiveSite {
  int requests = 0;
  int detailRequests = 0;
  int qualityRequests = 0;
  Completer<LivePlayUrl>? nextResponse;
  bool offline = false;
  bool record = false;
  bool failRefresh = false;
  final requestedDetails = <LiveRoomDetail>[];
  final requestedQualities = <LivePlayQuality>[];

  @override
  Future<LiveRoomDetail> getRoomDetail({required String roomId}) async {
    detailRequests++;
    if (failRefresh) throw StateError('provider unavailable');
    return _detail(
      data: 'fresh-signature-$detailRequests',
      status: !offline,
      isRecord: record,
    );
  }

  @override
  Future<List<LivePlayQuality>> getPlayQualites({
    required LiveRoomDetail detail,
  }) async {
    qualityRequests++;
    return [LivePlayQuality(quality: 'high', data: detail.data)];
  }

  @override
  Future<LivePlayUrl> getPlayUrls({
    required LiveRoomDetail detail,
    required LivePlayQuality quality,
  }) async {
    requests++;
    requestedDetails.add(detail);
    requestedQualities.add(quality);
    return nextResponse == null
        ? LivePlayUrl(
            urls: [
              'https://first.example/live?generation=$requests',
              'https://second.example/live?generation=$requests',
            ],
            headers: {'Referer': 'https://room.example/'},
          )
        : await nextResponse!.future;
  }
}

// The controller, command queue, Player wrapper and event subscriptions are
// real. Only the native boundary and HTTP provider are replaced.
class _NativePlayer extends PlatformPlayer {
  _NativePlayer() : super(configuration: const PlayerConfiguration());

  final opens = <Playable>[];
  final jumps = <int>[];
  Completer<void>? holdOpen;
  void Function()? onOpen;
  int disposals = 0;
  int stops = 0;
  int pauses = 0;
  int resumes = 0;
  final openPlayFlags = <bool>[];

  void emitError(String message) => errorController.add(message);
  void emitCompleted() {
    state = state.copyWith(completed: true, playing: false);
    completedController.add(true);
  }

  void emitPlaying() {
    state = state.copyWith(playing: true);
    playingController.add(true);
  }

  void emitPosition(Duration position) => positionController.add(position);

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    opens.add(playable);
    openPlayFlags.add(play);
    completedController.add(false);
    onOpen?.call();
    await holdOpen?.future;
    state = state.copyWith(completed: false, playing: play);
  }

  @override
  Future<void> pause() async {
    pauses++;
    state = state.copyWith(playing: false);
  }

  @override
  Future<void> play() async {
    resumes++;
    emitPlaying();
  }

  @override
  Future<void> jump(int index) async {
    jumps.add(index);
  }

  @override
  Future<void> stop() async {
    stops++;
  }

  @override
  Future<void> dispose() async {
    disposals++;
    await super.dispose();
  }
}

class _Room extends LiveRoomController {
  _Room(_Site provider, this.native)
    : super(
        pSite: Site(
          id: provider is _DouyinRecoveryProvider ? 'douyin' : 'douyu',
          liveSite: provider,
          logo: '',
          name: 'test',
        ),
        pRoomId: '71415',
      );

  final _NativePlayer native;
  int failureNotifications = 0;
  late final _testPlayer = Player(platformPlayer: native);

  @override
  Player get player => _testPlayer;

  @override
  void showPlaybackFailure() => failureNotifications++;

  @override
  Future<void> resetSystem() async {}

  @override
  Future<void> loadData() async {}

  // Exercise the real room refresh while keeping unrelated chat/history
  // services out of the native-playback fixture.
  Future<void> refreshFromProvider() => super.loadData();

  @override
  void addHistory() {}

  @override
  void getSuperChatMessage() {}

  @override
  void initDanmau() {
    if (site.id == 'douyin') super.initDanmau();
  }

  @override
  void addSysMsg(String message) {}

  @override
  Future<int> getQualityLevel() async => 2;
}

class _Database extends DBService {
  @override
  bool getFollowExist(String id) => false;
}

Future<void> _settle() async {
  await Future<void>.delayed(const Duration(milliseconds: 350));
}

Future<void> _until(bool Function() predicate) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!predicate() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(
    predicate(),
    isTrue,
    reason: 'recovery did not reach its expected state',
  );
}

LiveRoomDetail _detail({
  dynamic data,
  bool status = true,
  bool isRecord = false,
  String? showTime,
  Object? danmakuData,
}) => LiveRoomDetail(
  roomId: '71415',
  title: 'test',
  cover: '',
  userName: '',
  userAvatar: '',
  online: 1,
  status: status,
  isRecord: isRecord,
  showTime: showTime,
  danmakuData: danmakuData,
  url: '',
  data: data,
);

Future<_Room> _start(_Site provider, _NativePlayer native) async {
  final room = _Room(provider, native);
  room.detail.value = _detail(data: 'expired-signature');
  room.liveStatus.value = true;
  room.qualites.value = [LivePlayQuality(quality: 'high', data: 1)];
  room.currentQuality = 0;
  room.initStream();
  await room.getPlayUrl();
  addTearDown(() async {
    await room.closePlayer();
    room.scrollController.dispose();
  });
  return room;
}

const _previousBroadcast = '7711164227318254351';
const _currentBroadcast = '7711164227318254352';

DouyinDanmakuArgs _args(String id) => DouyinDanmakuArgs(
  roomId: id,
  webRid: '71415',
  userId: '7100000000000000222',
  cookie: 'ttwid=fixture',
);

class _RecordingChat extends LiveDanmaku {
  final started = <String>[];
  int stops = 0;

  @override
  Future<void> stop() async => stops++;
  @override
  Future<void> start(dynamic data) async {
    started.add((data as DouyinDanmakuArgs).roomId);
  }
}

class _DouyinRecoveryProvider extends _Site {
  final chat = _RecordingChat();
  String broadcast = _currentBroadcast;
  final times = <String, Completer<String?>>{};
  final timeRequests = <String>[];

  @override
  Future<String?> resolveLiveStartTime(LiveRoomDetail detail) async {
    final args = detail.danmakuData;
    if (args is! DouyinDanmakuArgs) return null;
    timeRequests.add(args.roomId);
    return times[args.roomId]?.future;
  }

  @override
  LiveDanmaku getDanmaku() => chat;

  @override
  Future<LiveRoomDetail> getRoomDetail({required String roomId}) async {
    detailRequests++;
    return _detail(
      data: 'new-stream',
      status: !offline,
      danmakuData: offline ? null : _args(broadcast),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    Get.put<AppSettingsController>(_Settings());
    Get.put<DBService>(_Database());
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler(
          'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle',
          (_) async => const StandardMessageCodec().encodeMessage([null]),
        );
  });
  tearDown(() => Get.reset());

  testWidgets('room duration is shown immediately when start time is known', (
    tester,
  ) async {
    final room = LiveRoomController(
      pSite: Site(id: 'douyin', liveSite: _Site(), logo: '', name: 'test'),
      pRoomId: '123',
    );
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    try {
      room.detail.value = _detail(showTime: '${now - 3661}');
      room.startLiveDurationTimer();
      expect(room.liveDuration.value, startsWith('01:01:'));

      room.detail.value = _detail();
      room.startLiveDurationTimer();
      expect(room.liveDuration.value, '--:--:--');
    } finally {
      room.detail.value = null;
      room.startLiveDurationTimer();
      room.scrollController.dispose();
    }
  });

  const loadingKey = ValueKey('playback-refresh-loading');

  Future<void> prepareDialogs(WidgetTester tester) async {
    // These tests exercise playback refresh, not dialog animation. The real
    // controller shows/dismisses loading inside runAsync; an indeterminate
    // spinner can otherwise keep pumpAndSettle alive across that zone boundary.
    final previousLoading = SmartDialog.config.loading;
    SmartDialog.config.loading = SmartConfigLoading(
      useAnimation: false,
      leastLoadingTime: Duration.zero,
    );
    addTearDown(() => SmartDialog.config.loading = previousLoading);
    await tester.pumpWidget(
      MaterialApp(
        builder: FlutterSmartDialog.init(
          loadingBuilder: (_) => const SizedBox(key: loadingKey),
        ),
        home: const Scaffold(body: SizedBox()),
      ),
    );
  }

  Future<void> finishDialogs(WidgetTester tester) async {
    // Let the controller's unawaited dismiss finish in the same real async
    // environment as showLoading, while explicitly checking the visible UI.
    // Do not merely unmount a still-visible loading dialog to make tests pass.
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    await tester.pump();
    while (find.byKey(loadingKey).evaluate().isNotEmpty &&
        DateTime.now().isBefore(deadline)) {
      await tester.runAsync(() =>
          Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }
    expect(find.byKey(loadingKey), findsNothing,
        reason: 'room refresh must dismiss its loading dialog');
    await tester.pumpWidget(const SizedBox.shrink());
  }

  testWidgets('manual refresh stops a confirmed offline stream', (
    tester,
  ) async {
    await prepareDialogs(tester);
    await tester.runAsync(() async {
      final provider = _Site();
      final native = _NativePlayer();
      final room = await _start(provider, native);
      provider.offline = true;

      await room.refreshFromProvider();

      expect(room.loadError.value, isFalse);
      expect(room.liveStatus.value, isFalse);
      expect(native.stops, 1);
      expect(native.opens, hasLength(1));
    });
    await finishDialogs(tester);
  });

  testWidgets('offline recordings remain playable on manual refresh', (
    tester,
  ) async {
    await prepareDialogs(tester);
    await tester.runAsync(() async {
      final provider = _Site();
      final native = _NativePlayer();
      final room = await _start(provider, native);
      provider.offline = true;
      provider.record = true;

      await room.refreshFromProvider();
      await _until(() => native.opens.length == 2);

      expect(room.loadError.value, isFalse);
      expect(room.liveStatus.value, isTrue);
      expect(native.stops, 0);
    });
    await finishDialogs(tester);
  });

  testWidgets('failed refresh does not stop an existing stream', (
    tester,
  ) async {
    await prepareDialogs(tester);
    await tester.runAsync(() async {
      final provider = _Site();
      final native = _NativePlayer();
      final room = await _start(provider, native);
      provider.failRefresh = true;

      await room.refreshFromProvider();

      expect(
        room.loadError.value,
        isFalse,
        reason: 'keep the playing video mounted after a failed refresh',
      );
      expect(native.stops, 0);
      expect(native.opens, hasLength(1));
      expect(room.playUrls, hasLength(2));
      expect(room.currentLineInfo.value, '线路1');
      provider.failRefresh = false;
      native.emitCompleted();
      await _until(() => native.opens.length == 2);
      expect(room.playHeaders, {'Referer': 'https://room.example/'});
    });
    await finishDialogs(tester);
  });

  testWidgets(
    'a pending refresh preserves the selection, including a late EOF',
    (tester) async {
      await prepareDialogs(tester);
      await tester.runAsync(() async {
        final provider = _Site();
        final native = _NativePlayer();
        final room = await _start(provider, native);
        final response = provider.nextResponse = Completer<LivePlayUrl>();
        final refresh = room.refreshFromProvider();
        await _until(() => provider.requests == 2);
        final retained = room.playUrls.toList();
        native.emitCompleted();
        await _settle();
        final requests = provider.requests;
        provider.nextResponse = null;
        response.complete(LivePlayUrl(urls: []));
        await refresh;
        expect(retained, hasLength(2));
        expect(requests, 2, reason: 'only one source lookup at a time');
        await _until(() => native.opens.length == 2);
        expect(provider.requests, 3);
        expect(room.loadError.value, isFalse);
      });
      await finishDialogs(tester);
    },
  );

  test(
    'a rejected quality does not replace the playing stream or its labels',
    () async {
      final provider = _Site();
      final native = _NativePlayer();
      final room = await _start(provider, native);
      room.qualites.add(LivePlayQuality(quality: 'low', data: 2));
      final previous = room.playUrls.toList();
      provider.nextResponse = Completer<LivePlayUrl>()
        ..complete(LivePlayUrl(urls: []));
      room.currentQuality = 1;
      await room.getPlayUrl();
      expect(room.currentQuality, 0);
      expect(room.currentQualityInfo.value, 'high');
      expect(room.playUrls, previous);
      room.changePlayLine(1);
      await _until(() => native.opens.length == 2);
      expect((native.opens.last as Media).uri, previous.last);
    },
  );

  test(
    'recovery follows the selected host when fresh lines are reordered',
    () async {
      final provider = _Site();
      final native = _NativePlayer();
      final room = await _start(provider, native);
      room.changePlayLine(1);
      await _until(() => native.opens.length == 2);
      provider.nextResponse = Completer<LivePlayUrl>()
        ..complete(
          LivePlayUrl(
            urls: [
              'https://second.example/live?generation=2',
              'https://first.example/live?generation=2',
            ],
          ),
        );
      native.emitCompleted();
      await _until(() => native.opens.length == 3);
      expect(room.currentLineIndex, 0);
      expect((native.opens.last as Media).uri, contains('second.example'));
    },
  );

  test('a failed last line can fall back to an earlier line', () async {
    final provider = _Site();
    final native = _NativePlayer();
    final room = await _start(provider, native);
    room.changePlayLine(1);
    await _until(() => native.opens.length == 2);
    native.onOpen = () {
      if ((native.opens.last as Media).uri.contains('second.example')) {
        native.emitCompleted();
      }
    };
    room.mediaEnd();
    await _until(
      () => native.opens.length == 5 || room.failureNotifications > 0,
    );
    expect(room.failureNotifications, 0);
    expect((native.opens.last as Media).uri, contains('first.example'));
  });

  testWidgets('stale queued offline stop cannot stop a newer refresh', (
    tester,
  ) async {
    await prepareDialogs(tester);
    await tester.runAsync(() async {
      final provider = _Site();
      final native = _NativePlayer();
      final room = await _start(provider, native);
      final release = Completer<void>();
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      final started = Completer<void>();
      final held = room.runPlayerCommand(() async {
        started.complete();
        await release.future;
      });
      await started.future;
      provider.offline = true;
      final oldRefresh = room.refreshFromProvider();
      await _until(() => !room.liveStatus.value);
      provider.offline = false;
      final freshRefresh = room.refreshFromProvider();
      await _until(() => room.liveStatus.value);
      release.complete();
      await held;
      await oldRefresh;
      await freshRefresh;
      await _until(() => native.opens.length == 2);

      expect(room.loadError.value, isFalse);
      expect(room.liveStatus.value, isTrue);
      expect(native.stops, 0);
    });
    await finishDialogs(tester);
  });

  testWidgets('closing the player cancels a pending timed app exit', (
    tester,
  ) async {
    await tester.pumpWidget(const GetMaterialApp(home: Scaffold()));
    final room = _Room(_Site(), _NativePlayer());
    addTearDown(room.scrollController.dispose);
    room.autoExitEnable.value = true;
    room.autoExitMinutes.value = 0;
    room.setAutoExit();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();

    expect(find.text('定时关闭已到时,是否延迟关闭?'), findsOneWidget);
    final pendingExit = room.autoExitTimer;
    expect(pendingExit?.isActive, isTrue);
    await tester.runAsync(room.closePlayer);
    expect(pendingExit?.isActive, isFalse);
    Get.back(result: false);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 11));
  });

  test(
    'alternate CDN lines are not an auto-advancing native playlist',
    () async {
      final native = _NativePlayer();
      await _start(_Site(), native);

      expect(
        native.opens.single,
        isA<Media>(),
        reason: 'EOF must not independently start the next CDN in libmpv',
      );
    },
  );

  Future<_Room> openDouyin(
    _DouyinRecoveryProvider provider,
    _NativePlayer native,
  ) async {
    final room = await _start(provider, native);
    final args = _args(_previousBroadcast);
    room.detail.value = _detail(data: 'old-stream', danmakuData: args);
    room.initDanmau();
    await room.liveDanmaku.start(args);
    return room;
  }

  LiveMessage chat(String text) => LiveMessage(
    type: LiveMessageType.chat,
    userName: 'viewer',
    message: text,
    color: LiveMessageColor.white,
  );

  test(
    'start time cannot block playback or leak into a new broadcast',
    () async {
      final provider = _DouyinRecoveryProvider();
      final first = provider.times[_previousBroadcast] = Completer<String?>();
      final next = provider.times[_currentBroadcast] = Completer<String?>();
      final native = _NativePlayer();
      final room = await openDouyin(provider, native);
      room.startLiveDurationTimer();
      await room.getPlayUrl().timeout(const Duration(seconds: 2));
      expect(native.opens.length, 2);
      expect(provider.timeRequests, [_previousBroadcast]);
      expect(room.liveDuration.value, '--:--:--');
      room.changePlayLine(1);
      await _until(() => native.opens.length == 3);
      expect(provider.timeRequests, [_previousBroadcast]);
      native.emitCompleted();
      await _until(() => provider.timeRequests.length == 2);
      expect(provider.timeRequests.last, _currentBroadcast);
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      next.complete('${now - 3661}');
      await _until(() => room.liveDuration.value.startsWith('01:01:'));
      first.complete('${now - 7200}');
      await _settle();
      expect(room.liveDuration.value, startsWith('01:01:'));
    },
  );

  test('closing discards a pending duration lookup', () async {
    final provider = _DouyinRecoveryProvider();
    final pending = provider.times[_previousBroadcast] = Completer<String?>();
    final native = _NativePlayer();
    final room = await openDouyin(provider, native);
    room.startLiveDurationTimer();
    await room.getPlayUrl();
    expect(provider.timeRequests, [_previousBroadcast]);
    await room.closePlayer();
    pending.complete('1700000000');
    await _settle();
    expect(room.liveDuration.value, '--:--:--');
  });

  test('Douyin playback recovery switches chat to the new broadcast', () async {
    final provider = _DouyinRecoveryProvider();
    final native = _NativePlayer();
    final room = await openDouyin(provider, native);
    final oldBatch = provider.chat.onMessages!;
    oldBatch([chat('already visible')]);
    await _until(() => room.messages.isNotEmpty);

    provider.nextResponse = Completer<LivePlayUrl>();
    native.emitCompleted();
    await _until(() => provider.requests == 2);
    oldBatch([chat('old unpublished')]);
    provider.nextResponse!.complete(
      LivePlayUrl(urls: ['https://fresh.example/live']),
    );
    await _until(() => native.opens.length == 2);

    expect(provider.chat.started, [_previousBroadcast, _currentBroadcast]);
    expect(provider.chat.stops, 1);
    oldBatch([chat('old late')]);
    provider.chat.onMessages!([chat('new broadcast')]);
    await _until(() => room.messages.any((m) => m.message == 'new broadcast'));
    expect(room.messages.map((m) => m.message), [
      'already visible',
      'new broadcast',
    ]);
  });

  test(
    'Douyin same-broadcast playback recovery keeps the chat connection',
    () async {
      final provider = _DouyinRecoveryProvider()
        ..broadcast = _previousBroadcast;
      final native = _NativePlayer();
      await openDouyin(provider, native);
      native.emitCompleted();
      await _until(() => native.opens.length == 2);

      expect(provider.chat.started, [_previousBroadcast]);
      expect(provider.chat.stops, 0);
    },
  );

  test(
    'Douyin confirmed offline stops chat and rejects late messages',
    () async {
      final provider = _DouyinRecoveryProvider()..offline = true;
      final native = _NativePlayer();
      final room = await openDouyin(provider, native);
      final oldBatch = provider.chat.onMessages!;
      native.emitCompleted();
      await _until(() => native.stops == 1);
      expect(provider.chat.stops, 1);
      oldBatch([chat('old late')]);
      await _settle();
      expect(room.messages, isEmpty);
    },
  );

  test('switch and close reject callbacks from retired Douyin chat', () async {
    final provider = _DouyinRecoveryProvider();
    final native = _NativePlayer();
    final room = await openDouyin(provider, native);
    final oldBatch = provider.chat.onMessages!;

    room.resetRoom(room.site, 'next');
    await _until(() => native.stops == 1);
    room.initDanmau();
    final currentBatch = provider.chat.onMessages!;
    oldBatch([chat('old room')]);
    currentBatch([chat('current room')]);
    await _until(() => room.messages.isNotEmpty);
    expect(room.messages.map((m) => m.message), ['current room']);

    await room.closePlayer();
    currentBatch([chat('after close')]);
    expect(provider.chat.stops, 2);
    expect(room.messages.map((m) => m.message), ['current room']);
  });

  test(
    'five-minute EOF refreshes signed URLs and reopens without jump/seek',
    () async {
      final provider = _Site();
      final native = _NativePlayer();
      await _start(provider, native);

      // Replay the terminal event following the connection reset in both logs.
      native.emitCompleted();
      await _settle();

      expect(provider.requests, 2, reason: 'the expired URL must be refreshed');
      expect(provider.detailRequests, 1);
      expect(provider.qualityRequests, 1);
      expect(provider.requestedDetails.last.data, 'fresh-signature-1');
      expect(provider.requestedQualities.last.data, 'fresh-signature-1');
      expect(
        native.jumps,
        isEmpty,
        reason: 'jump calls play/seek on ended media',
      );
      expect(native.opens, hasLength(2));
      final reopened = native.opens.last as Media;
      expect(reopened.uri, contains('generation=2'));
      expect(reopened.httpHeaders, {'Referer': 'https://room.example/'});
    },
  );

  test(
    'error plus EOF from one failed stream reserves only one retry',
    () async {
      final provider = _Site();
      final native = _NativePlayer();
      final room = await _start(provider, native);
      provider.nextResponse = Completer<LivePlayUrl>();

      native.emitError('tcp: ffurl_read returned 0xdfb9b0bb');
      native.emitCompleted();
      await _settle();
      final attempts = room.mediaErrorRetryCount;
      await room.closePlayer();
      provider.nextResponse!.complete(
        LivePlayUrl(urls: ['https://fresh.example/live']),
      );
      await _settle();

      expect(attempts, 1, reason: 'error and EOF describe the same failure');
      expect(
        native.opens,
        hasLength(1),
        reason: 'close invalidates URL refresh',
      );
      expect(native.jumps, isEmpty);
    },
  );

  // Exercise the actual playback session under the widget binding's virtual
  // clock. The media_kit stream controllers in _start use real asynchronous
  // cleanup and are covered separately by the player tests below.
  Future<PlaybackSession> watch(
    _Site provider, {
    Future<void> Function()? stop,
  }) async {
    late final PlaybackSession session;
    session = PlaybackSession(
      site: () => provider,
      roomId: () => '71415',
      closed: () => false,
      qualityLevel: () async => 2,
      diagnostics: PlaybackDiagnostics(),
      onRoom: (_, _) async {},
      onSelection: (_) {},
      open: () async {
        session.opening();
        session.playing(true);
      },
      stop: stop ?? () async {},
      onFailure: (message, {required initial}) => fail(message),
    );
    await session.refresh();
    return session;
  }

  testWidgets('a late recovery stop cannot report failure on a new line', (
    tester,
  ) async {
    final provider = _Site();
    final release = Completer<void>();
    var stops = 0;
    final session = await watch(
      provider,
      stop: () {
        stops++;
        return release.future;
      },
    );
    try {
      provider.failRefresh = true;
      session.terminal(PlaybackTerminal.stalled);
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 310));
      }
      expect(stops, 1);
      await session.selectLine(1);
      release.complete();
      await tester.pump();
      expect(session.source?.line, 1);
      expect(session.ended, isFalse);
    } finally {
      session.invalidate();
    }
  });

  testWidgets('a silent live stall refreshes once without an error or EOF', (
    tester,
  ) async {
    final provider = _Site();
    final session = await watch(provider);
    try {
      session.position(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 31));
      await tester.pump(const Duration(milliseconds: 310));
      expect(provider.requests, 2);
      expect(provider.detailRequests, 2);
      expect(session.diagnostics.snapshot(), contains('terminal=stalled'));
    } finally {
      session.invalidate();
    }
  });

  testWidgets('progress, manual pause and close suppress the stall timer', (
    tester,
  ) async {
    final provider = _Site();
    final session = await watch(provider);
    for (var i = 1; i < 10; i++) {
      session.position(Duration(seconds: i * 9));
      await tester.pump(const Duration(seconds: 9));
    }
    session.playing(false);
    await tester.pump(const Duration(minutes: 2));
    expect(provider.requests, 1);
    session.playing(true);
    session.invalidate();
    await tester.pump(const Duration(minutes: 2));
    expect(provider.detailRequests, 1);
  });

  testWidgets('recordings are never reopened for a static playhead', (
    tester,
  ) async {
    final provider = _Site()..record = true;
    final session = await watch(provider);
    await tester.pump(const Duration(minutes: 2));
    expect(provider.requests, 1);
    session.invalidate();
  });

  test(
    'same-host lines with rotating signatures preserve the selected slot',
    () async {
      final provider = _Site();
      final native = _NativePlayer();
      LivePlayUrl signed(String token) => LivePlayUrl(
        urls: [
          'https://cdn.example/live.flv?line=1&token=$token',
          'https://cdn.example/live.flv?line=2&token=$token',
        ],
      );
      provider.nextResponse = Completer<LivePlayUrl>()..complete(signed('old'));
      final room = await _start(provider, native);
      room.changePlayLine(1);
      await _until(() => native.opens.length == 2);
      provider.nextResponse = Completer<LivePlayUrl>()..complete(signed('new'));
      room.mediaEnd();
      await _until(() => native.opens.length == 3);
      expect(room.currentLineIndex, 1);
      expect((native.opens.last as Media).uri, contains('line=2&token=new'));
    },
  );

  test(
    'decoder error with advancing playback leaves the stream open',
    () async {
      final provider = _Site();
      final native = _NativePlayer();
      final room = await _start(provider, native);
      native.emitPosition(const Duration(seconds: 30));
      native.emitError('decoder reported a bad frame');
      native.emitPosition(const Duration(seconds: 31));
      await Future<void>.delayed(const Duration(milliseconds: 1100));

      expect(provider.requests, 1);
      expect(native.opens, hasLength(1));
      expect(room.mediaErrorRetryCount, 0);
    },
  );

  test('Douyu keeps playing after a short gap in position updates', () async {
    final provider = _Site();
    final native = _NativePlayer();
    await _start(provider, native);
    native.emitPosition(const Duration(seconds: 30));
    native.emitError('decoder reported a bad frame');

    await Future<void>.delayed(const Duration(milliseconds: 1200));
    native.emitPosition(const Duration(seconds: 31));
    await _settle();

    expect(provider.requests, 1);
    expect(native.opens, hasLength(1));
  });

  testWidgets('a picker cannot apply stale indices after a new source opens', (
    tester,
  ) async {
    await prepareDialogs(tester);
    await tester.runAsync(() async {
      final native = _NativePlayer();
      final provider = _Site();
      final room = await _start(provider, native);
      final old = room.playbackSelection!;
      room.changePlayLine(1);
      await _until(() => native.opens.length == 2);
      room.chooseQuality(old, 0);
      room.chooseLine(old, 0);
      await room.runPlayerCommand(() async {});
      expect(room.currentLineIndex, 1);
      expect(native.opens.length, 2);
      expect(provider.requests, 1);
    });
    await finishDialogs(tester);
  });

  testWidgets(
    'toolbar fits narrow players and long quality labels',
    (tester) async {
      final room = _Room(_Site(), _NativePlayer());
      room.currentQualityInfo.value = '高清蓝光 1080P 60FPS 超高清原画';
      room.currentLineInfo.value = '线路12';
      room.liveDuration.value = '102:03:45';
      for (final width in [180.0, 296.0, 360.0, 496.0, 720.0]) {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MediaQuery(
                data: const MediaQueryData(textScaler: TextScaler.linear(1.6)),
                child: SizedBox(
                  width: width,
                  height: 48,
                  child: PlaybackToolbar(controller: room, fullScreen: true),
                ),
              ),
            ),
          ),
        );
        expect(tester.takeException(), isNull, reason: 'width=$width');
        expect(find.byTooltip('退出全屏或小窗'), findsOneWidget);
        if (width == 296) {
          await tester.tap(find.byTooltip('更多播放选项'));
          await tester.pumpAndSettle();
          expect(find.textContaining('高清蓝光'), findsOneWidget);
          expect(find.textContaining('线路12'), findsOneWidget);
          expect(find.text('弹幕设置'), findsOneWidget);
          expect(tester.takeException(), isNull);
          await tester.tapAt(const Offset(750, 500));
          await tester.pumpAndSettle();
        }
        if (width == 720) {
          expect(find.text('线路12'), findsOneWidget);
          expect(find.byTooltip('更多播放选项'), findsNothing);
        }
      }
      await tester.pumpWidget(const SizedBox.shrink());
      room.scrollController.dispose();
    },
    variant: const TargetPlatformVariant(<TargetPlatform>{
      TargetPlatform.android,
      TargetPlatform.iOS,
      TargetPlatform.windows,
    }),
  );

  test(
    'manual pause survives background, line change and live recovery',
    () async {
      AppSettingsController.instance.playerAutoPause.value = true;
      final native = _NativePlayer();
      final room = await _start(_Site(), native);
      room.requestPlayback(false);
      await room.runPlayerCommand(() async {});
      expect(native.pauses, 1);
      expect(room.manuallyPaused.value, isTrue);
      room.didChangeAppLifecycleState(AppLifecycleState.paused);
      await room.runPlayerCommand(() async {});
      room.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await room.runPlayerCommand(() async {});
      expect(native.resumes, 0);

      room.changePlayLine(1);
      await _until(() => native.opens.length == 2);
      native.emitCompleted();
      await _until(() => native.opens.length == 3);
      expect(native.openPlayFlags, [true, false, false]);
      room.requestPlayback(true);
      await room.runPlayerCommand(() async {});
      expect(room.manuallyPaused.value, isFalse);
      expect(native.resumes, 1);
      expect(native.state.playing, isTrue);
    },
  );

  testWidgets(
    'inline and fullscreen controls can resume a paused PiP player',
    (tester) async {
      final native = _NativePlayer();
      // Keep the media_kit stream controllers and player queue on the real
      // event loop, as in the room refresh tests. Only the widgets use fake time.
      final room = (await tester.runAsync(() => _start(_Site(), native)))!;
      Future<void> press(String label) async {
        await tester.tap(find.byTooltip(label));
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump();
      }

      try {
        room.showControlsState.value = true;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: PlaybackToggle(controller: room)),
          ),
        );
        expect(find.byTooltip('暂停播放'), findsOneWidget);
        await press('暂停播放');
        expect(native.pauses, 1);
        room.showControlsState.value = false;
        await tester.pump();
        expect(find.byTooltip('继续播放'), findsOneWidget);
        await press('继续播放');
        expect(native.resumes, 1);
        expect(find.byType(IconButton), findsNothing);
        room.showControlsState.value = true;
        room.lockControlsState.value = true;
        await tester.pump();
        expect(find.byType(IconButton), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      } finally {
        await tester.runAsync(room.closePlayer);
      }
    },
    variant: const TargetPlatformVariant(<TargetPlatform>{
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  test(
    'lifecycle pause waits for an open and close discards queued resume',
    () async {
      AppSettingsController.instance.playerAutoPause.value = true;
      final native = _NativePlayer();
      final room = await _start(_Site(), native);
      final release = native.holdOpen = Completer<void>();
      room.changePlayLine(1);
      await _until(() => native.opens.length == 2);

      room.didChangeAppLifecycleState(AppLifecycleState.paused);
      expect(native.pauses, 0);
      native.holdOpen = null;
      release.complete();
      await room.runPlayerCommand(() async {});
      expect(native.pauses, 1);

      final started = Completer<void>();
      final finish = Completer<void>();
      final blockingCommand = room.runPlayerCommand(() {
        started.complete();
        return finish.future;
      });
      await started.future;
      room.didChangeAppLifecycleState(AppLifecycleState.resumed);
      final closed = room.closePlayer();
      finish.complete();
      await blockingCommand;
      await closed;
      expect(native.resumes, 0);
      expect(native.disposals, 1);
    },
  );

  test(
    'background recovery opens paused and resumes only the replacement',
    () async {
      AppSettingsController.instance.playerAutoPause.value = true;
      final native = _NativePlayer();
      final room = await _start(_Site(), native);
      room.didChangeAppLifecycleState(AppLifecycleState.paused);
      await room.runPlayerCommand(() async {});
      expect(native.pauses, 1);

      native.emitCompleted();
      await _until(() => native.opens.length == 2);
      expect(native.openPlayFlags, [true, false]);
      expect(native.resumes, 0);

      room.didChangeAppLifecycleState(AppLifecycleState.inactive);
      await room.runPlayerCommand(() async {});
      expect(native.resumes, 0);
      room.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await room.runPlayerCommand(() async {});
      expect(native.resumes, 1);
    },
  );

  test('manual line selection rejects an older refresh response', () async {
    final provider = _Site();
    final native = _NativePlayer();
    final room = await _start(provider, native);
    provider.nextResponse = Completer<LivePlayUrl>();
    room.mediaEnd();
    await _until(() => provider.requests == 2);

    room.changePlayLine(1);
    await _until(() => native.opens.length == 2);
    provider.nextResponse!.complete(
      LivePlayUrl(urls: ['https://stale.example/live']),
    );
    await _settle();

    expect(native.opens, hasLength(2));
    expect((native.opens.last as Media).uri, contains('second.example'));
    expect(room.currentLineIndex, 1);
    expect(room.mediaErrorRetryCount, 0);
  });

  test('room switch invalidates a refresh before it can open old media',
      () async {
    final provider = _Site();
    final native = _NativePlayer();
    final room = await _start(provider, native);
    provider.nextResponse = Completer<LivePlayUrl>();
    room.mediaEnd();
    await _until(() => provider.requests == 2);

    room.resetRoom(room.site, 'another-room');
    provider.nextResponse!.complete(
      LivePlayUrl(urls: ['https://stale.example/live']),
    );
    await _settle();

    expect(room.roomId, 'another-room');
    expect(native.opens, hasLength(1));
    expect(native.stops, 1);
    expect(room.playUrls, isEmpty);
  });

  test('failure during replacement open is retried once after that open',
      () async {
    final provider = _Site();
    final native = _NativePlayer();
    final room = await _start(provider, native);
    final release = native.holdOpen = Completer<void>();
    room.mediaEnd();
    await _until(() => native.opens.length == 2);

    native.emitError('replacement failed');
    native.emitError('replacement failed');
    native.emitCompleted();
    await Future<void>.delayed(Duration.zero);
    native.holdOpen = null;
    release.complete();
    await _until(() => native.opens.length == 3);
    await _settle();

    expect(provider.requests, 3);
    expect(native.opens, hasLength(3));
    expect(room.mediaErrorRetryCount, 2);
    expect(native.jumps, isEmpty);
  });

  test('failed replacement streams exhaust a bounded budget across lines',
      () async {
    final provider = _Site();
    final native = _NativePlayer();
    final room = await _start(provider, native);
    native.onOpen = () => native.emitError('bad live stream');
    room.mediaEnd();
    await _until(() => room.errorMsg.value.contains('请刷新'));

    expect(provider.requests, 5); // Initial open + two retries on each line.
    expect(native.opens, hasLength(5));
    expect(native.stops, 1, reason: 'release the last failed native stream');
    expect(room.currentLineIndex, 1);
    expect(room.liveStatus.value, isTrue,
        reason:
            'a CDN failure alone does not prove the broadcaster is offline');
    native.emitError('another old error');
    await _settle();
    expect(native.opens, hasLength(5));
    expect(room.failureNotifications, 1);

    native.onOpen = null;
    room.changePlayLine(0);
    await _until(() => native.opens.length == 6);
    expect(room.errorMsg.value, isEmpty);
    expect(room.mediaErrorRetryCount, 0);
  });

  test('provider refresh failures also stop instead of retrying indefinitely',
      () async {
    final provider = _Site();
    final native = _NativePlayer();
    final room = await _start(provider, native);
    provider.failRefresh = true;
    room.requestPlayback(false);
    room.mediaEnd();
    await _until(() => room.errorMsg.value.contains('请刷新'));

    expect(provider.detailRequests, 4);
    expect(native.opens, hasLength(1));
    expect(native.stops, 1);
    expect(native.jumps, isEmpty);
    room.changePlayLine(1);
    await _until(() => native.opens.length == 2);
    expect(native.openPlayFlags.last, isFalse);
  });

  test('only sustained advancing position replenishes the retry budget',
      () async {
    final native = _NativePlayer();
    final room = await _start(_Site(), native);
    room.mediaEnd();
    await _until(() => native.opens.length == 2);

    native.emitPlaying();
    native.emitPosition(const Duration(seconds: 1200));
    await Future<void>.delayed(Duration.zero);
    expect(room.mediaErrorRetryCount, 1);
    native.emitPosition(const Duration(seconds: 1205));
    await Future<void>.delayed(Duration.zero);
    expect(room.mediaErrorRetryCount, 1);
    native.emitPosition(const Duration(seconds: 1211));
    await Future<void>.delayed(Duration.zero);
    expect(room.mediaErrorRetryCount, 0);

    room.mediaEnd();
    await _until(() => native.opens.length == 3);
    expect(room.mediaErrorRetryCount, 1);
    expect(room.currentLineIndex, 0);
  });

  test('briefly recovered streams cannot reload indefinitely', () async {
    final provider = _Site();
    final native = _NativePlayer();
    final room = await _start(provider, native);

    for (var attempt = 0; attempt < 6; attempt++) {
      room.mediaPosition(Duration.zero);
      room.mediaPosition(const Duration(seconds: 11));
      room.mediaEnd();
      await _until(() => native.opens.length == attempt + 2);
    }

    room.mediaPosition(Duration.zero);
    room.mediaPosition(const Duration(seconds: 11));
    room.mediaEnd();
    await _settle();
    expect(native.opens, hasLength(7));
    expect(provider.detailRequests, 6);
    expect(room.failureNotifications, 1);
    expect(native.stops, 1);
    expect(room.liveStatus.value, isTrue);

    await room.refreshFromProvider();
    expect(native.opens, hasLength(8));
    room.mediaEnd();
    await _until(() => native.opens.length == 9);
  });

  test(
    'confirmed offline room stops playback without reopening the URL',
    () async {
      final provider = _Site();
      final native = _NativePlayer();
      final room = await _start(provider, native);
      provider.offline = true;
      room.mediaEnd();
      await _until(() => native.stops == 1);

      expect(room.liveStatus.value, isFalse);
      expect(room.detail.value?.status, isFalse);
      expect(room.playUrls, isEmpty);
      expect(room.playHeaders, isNull);
      expect(room.currentQuality, -1);
      expect(provider.requests, 1);
      expect(native.opens, hasLength(1));
    },
  );

  test(
    'close waits for replacement open and rejects further commands',
    () async {
      final native = _NativePlayer();
      final room = await _start(_Site(), native);
      final release = native.holdOpen = Completer<void>();
      room.changePlayLine(1);
      await _until(() => native.opens.length == 2);
      final closed = room.closePlayer();
      room.changePlayLine(0);
      expect(native.disposals, 0);

      release.complete();
      await closed;
      expect(native.disposals, 1);
      expect(native.opens, hasLength(2));
    },
  );

  test('close during retry delay prevents even a provider request', () async {
    final provider = _Site();
    final native = _NativePlayer();
    final room = await _start(provider, native);
    room.mediaEnd();
    await room.closePlayer();
    await _settle();

    expect(provider.detailRequests, 0);
    expect(provider.requests, 1);
    expect(native.opens, hasLength(1));
  });
}
