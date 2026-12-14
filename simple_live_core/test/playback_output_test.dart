import 'package:simple_live_core/simple_live_core.dart';
import 'package:test/test.dart';

void main() {
  const ios = PlaybackOutput('ios');
  const android = PlaybackOutput('android');

  test('iOS ignores Android compatibility and imported driver settings', () {
    final config = ios.video(
      hardwareDecode: true,
      compatibilityMode: true,
      driver: 'mediacodec_embed',
      decoder: 'mediacodec',
    );
    expect(config.vo, 'libmpv');
    expect(config.hwdec, 'videotoolbox-copy');
    expect(config.hardwareSurface, isFalse);
    expect(ios.supportsAudio('audiotrack'), isFalse);
    expect(ios.supportsAudio('audiounit'), isTrue);
    expect(android.supportsAudio('audiounit'), isFalse);
    expect(android.supportsDecoder('videotoolbox-copy'), isFalse);
  });

  test('hardware decoding off overrides a stale embedded hardware driver', () {
    for (final target in [android, ios, const PlaybackOutput('windows')]) {
      final config = target.video(
        hardwareDecode: false,
        compatibilityMode: true,
        driver: target == android ? 'mediacodec_embed' : null,
        decoder: 'auto',
      );
      expect(config.hwdec, 'no');
      expect(config.vo, isNot('mediacodec_embed'));
      expect(config.hardwareSurface, isFalse);
    }
  });

  test('Android selects an embedded surface only in compatibility mode', () {
    expect(android.video(hardwareDecode: true, compatibilityMode: true), (
      vo: 'mediacodec_embed',
      hwdec: 'mediacodec',
      hardwareSurface: true,
    ));
    expect(
      android.video(hardwareDecode: true, compatibilityMode: false).hwdec,
      isNull,
    );
    expect(
      android
          .video(
            hardwareDecode: true,
            compatibilityMode: true,
            driver: 'gpu',
            decoder: 'auto-safe',
          )
          .vo,
      'gpu',
    );
  });

  test('desktop driver overrides remain available', () {
    const linux = PlaybackOutput('linux');
    expect(
      linux.video(
        hardwareDecode: true,
        compatibilityMode: true,
        driver: 'x11',
        decoder: 'vaapi',
      ),
      (vo: 'x11', hwdec: 'vaapi', hardwareSurface: true),
    );
    expect(linux.supportsAudio('pulse'), isTrue);
  });
}
