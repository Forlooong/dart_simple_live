import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Twelve seconds of silent FLV, using two original 96×64 gray frames
/// encoded with x264 Baseline at 10 fps (all keyframes, no SEI).
/// No credentials, media downloads, bundled assets or gallery access.
Future<File> createPlaybackFixture(Directory directory) async {
  final clip = File('${directory.path}/playback.flv');
  return clip.writeAsBytes(playbackFixtureBytes());
}

Uint8List playbackFixtureBytes({int frameCount = 120}) {
  RangeError.checkValueInInterval(frameCount, 1, 120, 'frameCount');
  final bytes = BytesBuilder()
    ..add([0x46, 0x4c, 0x56, 1, 1, 0, 0, 0, 9, 0, 0, 0, 0]);

  // The payloads are smaller than 256 bytes and timestamps fit in 16 bits.
  void videoTag(int milliseconds, Uint8List payload) {
    bytes
      ..add([9, 0, 0, payload.length])
      ..add([0, milliseconds >> 8, milliseconds & 255, 0, 0, 0, 0])
      ..add(payload)
      ..add([0, 0, 0, payload.length + 11]);
  }

  videoTag(
    0,
    base64Decode('FwAAAAABQsAK/+EAFGdCwArcYmhAAAADAEAAAAUjxIngAQAFaM4PLIA='),
  );
  final frames = [
    base64Decode('FwEAAAAAAAAdZYiEBLyYoAAsLycnJycnXXXXXXXXXXXXXXXXXXg='),
    base64Decode('FwEAAAAAAAAdZYiCAX8mKAAMvMnJycnJ1111111111111111114='),
  ];
  for (var i = 0; i < frameCount; i++) {
    videoTag(i * 100, frames[i % frames.length]);
  }
  return bytes.takeBytes();
}
