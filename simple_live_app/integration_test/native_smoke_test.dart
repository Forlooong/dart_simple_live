import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:danmaku_native/danmaku_native.dart';
import 'package:dart_quickjs/controlled_regex.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:simple_live_app/modules/live_room/player/live_picture_in_picture.dart';
import 'package:simple_live_core/simple_live_core.dart' show PlaybackOutput;

import 'playback_fixture.dart';
import 'playback_recovery.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'mobile player renders, pauses, captures, resumes and recovers from EOF',
    (tester) async {
      const deadline = Duration(seconds: 15);
      final directory = await Directory.systemTemp.createTemp('live-playback-');
      addTearDown(() => directory.delete(recursive: true));
      final clip = await createPlaybackFixture(directory);
      MediaKit.ensureInitialized();
      final player = Player(
        configuration: const PlayerConfiguration(muted: true),
      );
      addTearDown(player.dispose);
      final output = PlaybackOutput(
        Platform.operatingSystem,
      ).video(hardwareDecode: false, compatibilityMode: false);
      final video = VideoController(
        player,
        configuration: VideoControllerConfiguration(
          vo: output.vo,
          hwdec: output.hwdec,
          enableHardwareAcceleration: output.hardwareSurface,
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Video(
              controller: video,
              controls: NoVideoControls,
              wakelock: false,
            ),
          ),
        ),
      );
      await (player.platform as NativePlayer).setProperty(
        'cache-on-disk',
        'no',
      );
      await player.open(Media(clip.path)).timeout(deadline);
      await video.waitUntilFirstFrameRendered.timeout(deadline);
      await player.stream.position
          .firstWhere((p) => p.inMilliseconds >= 300)
          .timeout(deadline);
      expect(video.id.value, isNotNull);
      expect(player.state.width, 96);
      expect(player.state.height, 64);
      await player.pause();
      expect(player.state.playing, isFalse);
      final image = await player.screenshot().timeout(deadline);
      expect(image, isNotNull);
      expect(image!.take(2), [0xff, 0xd8]);
      final pausedAt = player.state.position;
      await player.play();
      await player.stream.position
          .firstWhere((p) => p > pausedAt)
          .timeout(deadline);

      // Availability can legitimately be false in a simulator. A missing
      // channel on a supported OS is a registration failure.
      final supportsChannel =
          Platform.isAndroid ||
          int.parse(
                (await DeviceInfoPlugin().iosInfo).systemVersion
                    .split('.')
                    .first,
              ) >=
              15;
      if (supportsChannel) {
        final supported = await LivePictureInPicture.channel.invokeMethod<bool>(
          'available',
        );
        expect(supported, isNotNull);
      }
      await player.stop();
      expect(player.state.playing, isFalse);
      await verifyNativeRecovery(player);
      expect(player.state.playing, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    skip: !Platform.isAndroid && !Platform.isIOS,
  );

  testWidgets('packaged native decoder, filter and ECMAScript interrupt work', (
    tester,
  ) async {
    final decoder = await NativeWorker.start(1);
    final filter = await NativeWorker.start(0, filtering: true);
    try {
      final encoded = await decoder.call(
          'encode',
          encodeWire({
            'v': 1,
            'kind': 'bili',
            'operation': 5,
            'text': utf16Bytes(jsonEncode({
              'cmd': 'DANMU_MSG',
              'info': [
                [0, 0, 0, 0xffffff],
                '你好😀',
                [1, '用户']
              ],
            })),
          }));
      final decoded =
          await decoder.call('decode', encoded['wire'] as Uint8List);
      expect(utf16String((decoded['events'] as List).single['text']), '你好😀');
      await filter.call(
          'rules',
          encodeWire({
            'v': 1,
            'version': 1,
            'rules': [
              {'regex': true, 'text': utf16Bytes(r'a(?=b)')}
            ],
          }));
      final filtered = await filter.call(
          'filter',
          encodeWire({
            'v': 1,
            'version': 1,
            'texts': ['ab', 'ac', '😀'].map(utf16Bytes).toList(),
          }));
      expect(filtered['keep'], [false, true, true]);
    } finally {
      await decoder.close();
      await filter.close();
    }
    final surrogate = String.fromCharCode(0xd800);
    final exact = ControlledRegex([surrogate]);
    try {
      expect(exact.keep([surrogate, '�']), [false, true]);
    } finally {
      exact.dispose();
    }
    final expensive = ControlledRegex([r'^(a+)+$']);
    try {
      expect(() => expensive.keep(['${'a' * 10000}!']), throwsStateError);
    } finally {
      expensive.dispose();
    }
  });
}
