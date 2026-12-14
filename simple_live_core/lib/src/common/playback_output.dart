/// Maps stored preferences to the drivers supported by the current device.
/// A backup may have been created on another platform.
class PlaybackOutput {
  const PlaybackOutput(this.platform);

  final String platform;
  bool get _android => platform == 'android';
  bool get _ios => platform == 'ios';

  bool supportsVideo(String driver) => switch (platform) {
    'ios' => driver == 'libmpv',
    'android' => const {'gpu', 'gpu-next', 'mediacodec_embed'}.contains(driver),
    _ => true,
  };

  bool supportsAudio(String driver) => switch (platform) {
    'ios' => const {'audiounit', 'null'}.contains(driver),
    'android' => const {
      'audiotrack',
      'opensles',
      'aaudio',
      'null',
    }.contains(driver),
    _ => true,
  };

  bool supportsDecoder(String driver) =>
      const {'no', 'yes', 'auto', 'auto-safe', 'auto-copy'}.contains(driver) ||
      switch (platform) {
        'ios' => driver == 'videotoolbox-copy',
        'android' => driver == 'mediacodec' || driver == 'mediacodec-copy',
        _ => true,
      };

  String get defaultVideo => _android ? 'gpu' : 'libmpv';
  String get defaultDecoder =>
      _android ? 'auto-safe' : (_ios ? 'videotoolbox-copy' : 'auto');

  ({String? vo, String? hwdec, bool hardwareSurface}) video({
    required bool hardwareDecode,
    required bool compatibilityMode,
    String? driver,
    String? decoder,
  }) {
    final custom = driver != null;
    final vo = custom && supportsVideo(driver) ? driver : null;
    final hw = decoder != null && supportsDecoder(decoder) ? decoder : null;
    final hardware = hardwareDecode && hw != 'no';
    if (_ios) {
      // iOS suspends OpenGL rendering in the background. Use media_kit's
      // CVPixelBuffer output for PiP, independently of VideoToolbox decoding.
      return (
        vo: 'libmpv',
        hwdec: hardware ? (hw ?? defaultDecoder) : 'no',
        hardwareSurface: false,
      );
    }
    if (_android &&
        hardware &&
        (vo == 'mediacodec_embed' || (!custom && compatibilityMode))) {
      return (
        vo: 'mediacodec_embed',
        hwdec: 'mediacodec',
        hardwareSurface: true,
      );
    }
    return (
      vo: _android && vo == 'mediacodec_embed' ? null : vo,
      hwdec: hardware ? hw : 'no',
      hardwareSurface: hardware,
    );
  }
}
