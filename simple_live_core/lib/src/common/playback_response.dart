import 'dart:async';

import 'core_error.dart';
import 'request_context.dart';

Never invalidPlayback(String site) => throw CoreError(
  '平台播放响应格式异常',
  kind: CoreErrorKind.schemaChanged,
  site: site,
);

Map playbackMap(dynamic value, String site) =>
    value is Map ? value : invalidPlayback(site);

/// Some endpoints return an empty array for absent optional metadata.
/// Required room, status and stream objects still need strict validation.
Map optionalPlaybackMap(Object? value) => value is Map ? value : const {};

List playbackList(dynamic value, String site) =>
    value is List ? value : invalidPlayback(site);

/// Providers return Unix times in seconds or milliseconds. Missing and
/// future values must not produce a bogus duration for a live broadcast.
String? playbackStartSeconds(Object? value) {
  final raw = int.tryParse(value?.toString().trim() ?? '');
  if (raw == null || raw <= 0) return null;
  final seconds = raw >= 100000000000 ? raw ~/ 1000 : raw;
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  return seconds <= now ? seconds.toString() : null;
}

Map playbackData(dynamic response, String site, {String codeKey = 'code'}) {
  final root = playbackMap(response, site);
  final code = root[codeKey];
  if (code is! int) invalidPlayback(site);
  if (code != 0) {
    throw CoreError(
      '平台拒绝播放请求',
      site: site,
      kind: switch (code) {
        -101 || 401 || 403 => CoreErrorKind.authRequired,
        -412 || 429 => CoreErrorKind.rateLimited,
        _ => CoreErrorKind.noPlayableSource,
      },
    );
  }
  return playbackMap(root['data'], site);
}

String? validPlaybackUrl(Object? value) {
  if (value is! String ||
      value.isEmpty ||
      value.contains(RegExp(r'[\x00-\x20\x7f\\]'))) {
    return null;
  }
  final uri = Uri.tryParse(value);
  if (uri == null ||
      !['https', 'http'].contains(uri.scheme) ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      (uri.hasPort && (uri.port <= 0 || uri.port > 65535))) {
    return null;
  }
  // Retain the exact signed query and escaping supplied by the provider.
  return value;
}

String playbackUrl(dynamic value, String site) =>
    validPlaybackUrl(value) ?? invalidPlayback(site);

/// Limit provider pressure, retain server ordering, and keep usable candidates
/// when another CDN fails. Cancellation still belongs to the whole attempt.
Future<List<String>> collectPlaybackUrls<T>(
  List<T> candidates,
  Future<String> Function(T) load,
  String site,
) async {
  final parent = RequestContext.current;
  final context = RequestContext.child();
  final results = List<String?>.filled(candidates.length, null);
  final failures = <CoreError>[];
  Timer? grace;
  var enough = false;
  Future<void> collect() async {
    var next = 0;
    Future<void> worker() async {
      while (next < candidates.length) {
        RequestContext.current?.check();
        final index = next++;
        try {
          final value = await load(candidates[index]);
          context.check();
          results[index] = playbackUrl(value, site);
          if (grace == null && candidates.length > 1) {
            // Keep the provider's order but do not lose an already working
            // line waiting for a backup to exhaust the whole request budget.
            final left = parent?.remaining ?? context.remaining;
            final wait = (left.inMilliseconds ~/ 2).clamp(1, 1500);
            grace = Timer(Duration(milliseconds: wait), () {
              enough = true;
              context.cancel();
            });
          }
        } on CoreError catch (error) {
          if (error.kind == CoreErrorKind.cancelled) rethrow;
          failures.add(error);
        } catch (_) {
          failures.add(
            CoreError(
              '平台播放响应格式异常',
              kind: CoreErrorKind.schemaChanged,
              site: site,
            ),
          );
        }
      }
    }

    await Future.wait(
      List.generate(candidates.length > 1 ? 2 : 1, (_) => worker()),
      eagerError: true,
    );
  }

  try {
    await context.run(collect);
  } on CoreError catch (error) {
    if (!enough || error.kind != CoreErrorKind.cancelled) rethrow;
  } finally {
    grace?.cancel();
  }
  parent?.check();
  final urls = results.whereType<String>().toSet().toList();
  if (urls.isNotEmpty) return urls;
  for (final kind in [CoreErrorKind.rateLimited, CoreErrorKind.authRequired]) {
    if (failures.isNotEmpty &&
        failures.every((failure) => failure.kind == kind)) {
      throw failures.first;
    }
  }
  throw CoreError(
    '没有可用播放线路',
    kind: CoreErrorKind.noPlayableSource,
    site: site,
    failures: List.unmodifiable(failures),
  );
}
