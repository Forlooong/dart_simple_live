import 'dart:async';

import 'package:dio/dio.dart';

import 'core_error.dart';

/// One playback attempt shares a real transport cancellation token and deadline.
class RequestContext {
  static final Object _zoneKey = Object();
  static RequestContext? get current =>
      Zone.current[_zoneKey] as RequestContext?;

  /// Long-lived chat listeners and room timers outlive a source lookup.
  /// Preserve the caller's zone (including error handlers), only shadow the
  /// transport token. The caller still awaits the operation within its budget.
  static T outsideRequest<T>(T Function() operation) =>
      runZoned(operation, zoneValues: {_zoneKey: null});

  final CancelToken cancelToken = CancelToken();
  final Duration timeout;
  final Stopwatch _clock = Stopwatch()..start();
  late final Timer _timer;
  CoreError? _failure;

  RequestContext({this.timeout = const Duration(seconds: 30)}) {
    if (timeout <= Duration.zero) throw ArgumentError.value(timeout, 'timeout');
    _timer = Timer(timeout, _expire);
  }

  /// A child can stop waiting for optional data without cancelling playback.
  /// Parent timeout and cancellation still terminate all downstream work.
  factory RequestContext.child({
    Duration timeout = const Duration(seconds: 30),
  }) {
    final parent = current;
    parent?.check();
    final child = RequestContext(timeout: timeout);
    if (parent != null) {
      unawaited(
        parent.cancelToken.whenCancel.then((_) {
          child._abort(
            parent._failure ??
                CoreError('请求已取消', kind: CoreErrorKind.cancelled),
          );
        }),
      );
    }
    return child;
  }

  Duration get remaining => timeout - _clock.elapsed;
  bool get isCancelled => cancelToken.isCancelled;

  void cancel() => _abort(CoreError('请求已取消', kind: CoreErrorKind.cancelled));

  void _expire() => _abort(CoreError('请求超时', kind: CoreErrorKind.timeout));

  void _abort(CoreError error) {
    if (isCancelled) return;
    _failure = error;
    _timer.cancel();
    cancelToken.cancel(error);
  }

  void check() {
    if (_failure != null) throw _failure!;
    if (remaining <= Duration.zero) {
      _expire();
      throw _failure!;
    }
  }

  Future<T> run<T>(Future<T> Function() operation) async {
    try {
      check();
      // Signing and plugin futures may not implement Dio cancellation. Stop
      // awaiting them as well, and safely consume any late completion.
      final value = await Future.any<T>([
        runZoned(operation, zoneValues: {_zoneKey: this}),
        cancelToken.whenCancel.then<T>(
          (_) =>
              throw _failure ??
                  CoreError('请求已取消', kind: CoreErrorKind.cancelled),
        ),
      ]);
      check();
      return value;
    } catch (_) {
      if (_failure != null) throw _failure!;
      rethrow;
    } finally {
      _timer.cancel();
    }
  }
}
