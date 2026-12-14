import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_live_app/modules/live_room/player/live_picture_in_picture.dart';
import 'package:simple_live_app/modules/live_room/player/player_picture_in_picture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = LivePictureInPicture.channel;
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  final changed = <bool>[];
  final playback = <bool>[];
  late LivePictureInPicture pip;
  Completer<bool>? entry;
  bool available = true;

  Future<void> event(String name, bool value) {
    return messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(MethodCall(name, value)),
      (_) {},
    );
  }

  Future<bool> enter() =>
      pip.enter(width: 1080, height: 1920, textureId: 42, playing: true);

  setUp(() {
    calls.clear();
    changed.clear();
    playback.clear();
    available = true;
    entry = null;
    pip = LivePictureInPicture(
      onChanged: changed.add,
      onPlayback: playback.add,
    );
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'available') return available;
      if (call.method == 'enter') {
        return entry == null ? true : await entry!.future;
      }
      return true;
    });
  });

  tearDown(() {
    pip.dispose();
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
    'Android PiP keeps one keyed player without status polling',
    (tester) async {
      final key = GlobalKey();
      await pip.attach();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: PlayerPictureInPicture(
            status: pip.active,
            room: Center(child: SizedBox(key: key)),
            playerBuilder: (_) => SizedBox(key: key),
          ),
        ),
      );
      final original = key.currentContext;
      expect(await enter(), isTrue);
      await tester.pump(const Duration(minutes: 1));
      expect(tester.takeException(), isNull);
      expect(find.byKey(key), findsOneWidget);
      expect(key.currentContext, same(original));
      expect(find.byType(Center), findsNothing);
      await event('changed', false);
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(key.currentContext, same(original));
      expect(find.byType(Center), findsOneWidget);
      expect(calls.map((c) => c.method), ['available', 'enter']);
      expect(changed, [true, false]);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  test(
    'iOS reuses the texture, handles play/pause and releases on close',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      await pip.attach();
      expect(await enter(), isTrue);
      expect(calls.last.arguments, {
        'width': 1080,
        'height': 1920,
        'textureId': 42,
        'playing': true,
      });
      await event('playback', false);
      pip.updatePlaying(false);
      await event('playback', true);
      expect(playback, [false, true]);
      expect(calls.last.method, 'playing');
      pip.dispose();
      pip.dispose();
      expect(calls.where((c) => c.method == 'close'), hasLength(1));
    },
  );

  test('no entry on unsupported devices or before the first frame', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    available = false;
    await pip.attach();
    expect(await enter(), isFalse);
    available = true;
    await pip.attach();
    expect(
      await pip.enter(width: 0, height: 0, textureId: null, playing: true),
      isFalse,
    );
    expect(
      await pip.enter(
        width: 1080,
        height: 1920,
        textureId: null,
        playing: true,
      ),
      isFalse,
    );
    expect(calls.every((c) => c.method == 'available'), isTrue);
  });

  test(
    'exit during a pending enter cannot restore a stale PiP state',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      await pip.attach();
      entry = Completer();
      final result = enter();
      expect(pip.startingOrActive, isTrue);
      await event('changed', true);
      await event('changed', false);
      expect(pip.startingOrActive, isFalse);
      entry!.complete(true);
      expect(await result, isFalse);
      expect(pip.active.value, isFalse);
      expect(changed, [true, false]);
    },
  );

  test('a denied entry reconciles background playback exactly once', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    await pip.attach();
    entry = Completer();
    final pending = enter();
    await event('changed', false);
    expect(pip.startingOrActive, isFalse);
    entry!.complete(false);
    expect(await pending, isFalse);
    expect(changed, [false]);
  });

  test(
    'pause is preserved during entry and playback events end on exit',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      await pip.attach();
      expect(
        await pip.enter(
          width: 1920,
          height: 1080,
          textureId: 7,
          playing: false,
        ),
        isTrue,
      );
      expect(calls.last.arguments['playing'], isFalse);
      await event('changed', false);
      await event('playback', true);
      expect(playback, isEmpty);
    },
  );

  test('a superseded room cannot clean up the new room channel', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    await pip.attach();
    entry = Completer();
    final result = enter();
    final next = LivePictureInPicture(
      onChanged: changed.add,
      onPlayback: playback.add,
    );
    addTearDown(next.dispose);
    await next.attach();
    pip.dispose();
    entry!.complete(true);
    expect(await result, isFalse);
    await event('changed', true);
    expect(next.active.value, isTrue);
    expect(changed, [true]);
  });
}
