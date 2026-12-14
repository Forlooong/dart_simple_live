import '../interface/live_site.dart';
import '../model/live_play_quality.dart';
import '../model/live_room_detail.dart';
import 'core_error.dart';
import 'playback_diagnostics.dart';
import 'playback_response.dart';
import 'request_context.dart';

/// A complete selection. A failed lookup must never mutate the playing one.
class PlaybackSource {
  const PlaybackSource._(
    this.detail,
    this.qualities,
    this.qualityIndex,
    this.urls,
    this.headers,
    this.line,
  );

  final LiveRoomDetail detail;
  final List<LivePlayQuality> qualities;
  final int qualityIndex;
  final List<String> urls;
  final Map<String, String>? headers;
  final int line;

  LivePlayQuality get quality => qualities[qualityIndex];

  PlaybackSource selectLine(int index) =>
      PlaybackSource._(detail, qualities, qualityIndex, urls, headers, index);

  /// Change only the leading scheme. Re-encoding the query can invalidate its
  /// signature, and a nested http:// in a signed HTTPS URL is not the scheme.
  String url({bool forceHttps = false}) {
    final raw = urls[line];
    return forceHttps && raw.toLowerCase().startsWith('http://')
        ? 'https${raw.substring(4)}'
        : raw;
  }

  static Future<PlaybackSource> resolve({
    required LiveSite site,
    required LiveRoomDetail detail,
    required PlaybackDiagnostics diagnostics,
    required Future<int> Function() qualityLevel,
    required bool Function() current,
    PlaybackSource? previous,
    List<LivePlayQuality>? qualities,
    int? qualityIndex,
    int? targetLine,
  }) async {
    void check() {
      RequestContext.current?.check();
      if (!current()) throw CoreError('请求已取消', kind: CoreErrorKind.cancelled);
    }

    check();
    final options =
        qualities ??
        await diagnostics.measure<List<LivePlayQuality>>(
          PlaybackStage.quality,
          () => site.getPlayQualites(detail: detail),
        );
    check();
    if (options.isEmpty) {
      throw CoreError('没有可用清晰度', kind: CoreErrorKind.noPlayableSource);
    }
    final int index;
    if (qualityIndex != null) {
      index = qualityIndex;
    } else if (previous != null) {
      final selected = previous.quality;
      var match = selected.id == null
          ? -1
          : options.indexWhere((item) => item.id == selected.id);
      if (match < 0) {
        match = options.indexWhere((item) => item.quality == selected.quality);
      }
      index = match < 0
          ? previous.qualityIndex.clamp(0, options.length - 1)
          : match;
    } else {
      final level = await qualityLevel();
      check();
      index = switch (level) {
        2 => 0,
        0 => options.length - 1,
        _ => options.length ~/ 2,
      };
    }
    final result = await diagnostics.measure(
      PlaybackStage.urls,
      () => site.getPlayUrls(detail: detail, quality: options[index]),
    );
    check();
    final urls = result.urls
        .map(validPlaybackUrl)
        .whereType<String>()
        .toSet()
        .toList();
    if (urls.isEmpty) {
      throw CoreError('没有可用播放线路', kind: CoreErrorKind.noPlayableSource);
    }
    final headers = result.headers;
    return PlaybackSource._(
      detail,
      List.unmodifiable(options),
      index,
      List.unmodifiable(urls),
      headers == null ? null : Map.unmodifiable(headers),
      previous == null
          ? 0
          : previous._matchingLine(urls, targetLine ?? previous.line),
    );
  }

  int _matchingLine(List<String> fresh, int target) {
    final original = urls[target];
    final unchanged = fresh.indexOf(original);
    if (unchanged >= 0) return unchanged;
    final old = Uri.parse(original);
    final fallback = target.clamp(0, fresh.length - 1);
    int? path;
    int? host;
    for (var i = 0; i < fresh.length; ++i) {
      final candidate = Uri.parse(fresh[i]);
      if (candidate.authority != old.authority) continue;
      if (candidate.path == old.path) {
        // Some CDNs distinguish lines only by a signed query parameter.
        if (i == fallback) return i;
        path ??= i;
      }
      if (_format(candidate) == _format(old) &&
          (host == null || i == fallback)) {
        host = i;
      }
    }
    return path ?? host ?? fallback;
  }

  /// Signed query strings may refer to another media URL. Only identify
  /// the container when the path itself has a known extension.
  static String lineLabel(int index, String url) {
    final uri = Uri.tryParse(url);
    final format = uri == null ? null : _format(uri);
    final line = '线路${index + 1}';
    return format == null ? line : '$line · $format';
  }

  static String? _format(Uri uri) {
    final path = uri.path.toLowerCase();
    if (path.endsWith('.m3u8')) return 'HLS';
    if (path.endsWith('.flv')) return 'FLV';
    return null;
  }
}
