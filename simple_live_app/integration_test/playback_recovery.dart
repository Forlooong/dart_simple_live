import 'dart:async';
import 'dart:io';

import 'package:media_kit/media_kit.dart';
import 'package:simple_live_core/simple_live_core.dart';

import 'playback_fixture.dart';

/// Each lookup rotates the URL and header together. Retrying the old media
/// will only ever get 1.2 seconds of video.
class _LoopbackSite extends LiveSite {
  _LoopbackSite(this.port);

  final int port;
  int lookups = 0;

  @override
  Future<LiveRoomDetail> getPlaybackDetail({required String roomId}) async =>
      LiveRoomDetail(
        roomId: roomId,
        status: true,
        title: 'fixture',
        cover: '',
        userName: '',
        userAvatar: '',
        online: 0,
        url: '',
        data: ++lookups,
      );

  @override
  Future<List<LivePlayQuality>> getPlayQualites({
    required LiveRoomDetail detail,
  }) async => [LivePlayQuality(quality: 'fixture', data: detail.data)];

  @override
  Future<LivePlayUrl> getPlayUrls({
    required LiveRoomDetail detail,
    required LivePlayQuality quality,
  }) async => LivePlayUrl(
    urls: ['http://127.0.0.1:$port/live.flv?n=${quality.data}'],
    headers: {'X-Fixture': 'source-${detail.data}'},
  );
}

/// Exercise a real demuxer EOF with no public provider or platform account.
/// The caller owns the player and its video surface.
Future<void> verifyNativeRecovery(Player player) async {
  final native = player.platform as NativePlayer;
  await native.setProperty('force-seekable', 'no');
  await native.setProperty('cache-on-disk', 'no');
  await native.setProperty('http-proxy', '');
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final site = _LoopbackSite(server.port);
  final served = <String>{};
  var invalidHeaders = false;
  server.listen((request) async {
    final n = request.uri.queryParameters['n'] ?? '';
    served.add(n);
    if (request.headers.value('X-Fixture') != 'source-$n') {
      invalidHeaders = true;
    }
    try {
      request.response.headers.set(
        HttpHeaders.contentTypeHeader,
        'video/x-flv',
      );
      request.response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
      request.response.add(
        playbackFixtureBytes(frameCount: n == '1' ? 12 : 120),
      );
      await request.response.close();
    } on IOException {
      // A native stop can abandon a pending HTTP read.
    }
  });

  final queue = PlayerCommandQueue();
  var opens = 0;
  var ends = 0;
  var closed = false;
  final outcome = Completer<String?>();
  late final PlaybackSession session;
  session = PlaybackSession(
    site: () => site,
    roomId: () => 'loopback',
    closed: () => closed,
    qualityLevel: () async => 2,
    diagnostics: PlaybackDiagnostics(),
    onRoom: (_, _) async {},
    onSelection: (_) {},
    stop: () => queue.run(player.stop),
    onFailure: (message, {required initial}) {
      if (!outcome.isCompleted) outcome.complete(message);
    },
    open: () => queue.run(() async {
      final source = session.source!;
      session.opening();
      opens++;
      await player.open(Media(source.url(), httpHeaders: source.headers));
      session.playing(player.state.playing);
    }),
  );
  final subscriptions = [
    player.stream.playing.listen(session.playing),
    player.stream.position.listen((position) {
      session.position(position);
      if (opens >= 2 &&
          position.inMilliseconds >= 1800 &&
          !outcome.isCompleted) {
        outcome.complete(null);
      }
    }),
    player.stream.completed.listen((completed) {
      if (!completed) return;
      ends++;
      session.terminal(PlaybackTerminal.eof);
    }),
    player.stream.error.listen((_) {
      session.nativeError(
        douyu: false,
        playingOrBuffering: player.state.playing || player.state.buffering,
      );
    }),
  ];
  try {
    await session.refresh().timeout(const Duration(seconds: 10));
    final failure = await outcome.future.timeout(const Duration(seconds: 18));
    if (failure != null) throw StateError(failure);
    if (opens != 2 ||
        ends != 1 ||
        site.lookups != 2 ||
        invalidHeaders ||
        served.join(',') != '1,2' ||
        player.state.width != 96) {
      throw StateError(
        'Unexpected recovery: opens=$opens, EOF=$ends, '
        'requests=$served, invalidHeaders=$invalidHeaders',
      );
    }
  } finally {
    closed = true;
    session.invalidate();
    try {
      await Future.wait(subscriptions.map((s) => s.cancel()));
      await queue.close(player.stop);
    } finally {
      await server.close(force: true);
    }
  }
}
