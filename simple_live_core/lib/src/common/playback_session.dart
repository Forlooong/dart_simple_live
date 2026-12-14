import 'dart:async';

import '../interface/live_site.dart';
import '../model/live_play_quality.dart';
import '../model/live_room_detail.dart';
import 'core_error.dart';
import 'playback_diagnostics.dart';
import 'playback_recovery_window.dart';
import 'playback_source.dart';
import 'request_context.dart';

/// Owns the source and retry budget for one player, independent of its UI.
/// The app and TV supply their own native command queue and room side effects.
class PlaybackSession {
  PlaybackSession({
    required this.site,
    required this.roomId,
    required this.closed,
    required this.qualityLevel,
    required this.diagnostics,
    required this.onRoom,
    required this.onSelection,
    required this.open,
    required this.stop,
    required this.onFailure,
  });

  final LiveSite Function() site;
  final String Function() roomId;
  final bool Function() closed;
  final Future<int> Function() qualityLevel;
  final PlaybackDiagnostics diagnostics;
  final Future<void> Function(LiveRoomDetail, bool recovery) onRoom;
  final void Function(PlaybackSource?) onSelection;
  final Future<void> Function() open;
  final Future<void> Function() stop;
  final void Function(String, {required bool initial}) onFailure;

  final _window = PlaybackRecoveryWindow();
  RequestContext? _request;
  PlaybackSource? _source;
  PlaybackSource? get source => _source;
  int _revision = 0;
  int get revision => _revision;
  bool current(int rev) => rev == _revision && !closed();

  bool _busy = false;
  bool _failed = false;
  bool _exhausted = false;
  bool get ended => _failed || _source == null;
  int _attempts = 0;
  int _lineAttempts = 0;
  int get lineAttempts => _lineAttempts;
  Duration? _firstPosition;
  Duration? _lastPosition;
  Timer? _errorTimer;
  int? _retryLine;
  Timer? _progressTimer;
  int _idleIntervals = 0;
  bool _advanced = false;

  /// Watch only a playing live source. Two complete idle intervals allow
  /// ordinary buffering and short network gaps without churning on each frame.
  void playing(bool playing) {
    if (!playing ||
        closed() ||
        ended ||
        !_source!.detail.status ||
        _source!.detail.isRecord) {
      _stopWatching();
      return;
    }
    _progressTimer ??= Timer.periodic(const Duration(seconds: 10), (_) {
      if (closed() || ended) {
        _stopWatching();
        return;
      }
      _idleIntervals = _advanced ? 0 : _idleIntervals + 1;
      _advanced = false;
      if (_idleIntervals >= 2) terminal(PlaybackTerminal.stalled);
    });
  }

  void _stopWatching() {
    _progressTimer?.cancel();
    _progressTimer = null;
    _idleIntervals = 0;
    _advanced = false;
  }

  void _cancelError() {
    _errorTimer?.cancel();
    _errorTimer = null;
  }

  void _resetBudget() {
    _retryLine = null;
    _lineAttempts = 0;
    _attempts = 0;
    _exhausted = false;
  }

  void invalidate() {
    _revision++;
    _request?.cancel();
    _request = null;
    _busy = false;
    _failed = false;
    _cancelError();
    _stopWatching();
    _window.reset();
    _resetBudget();
    _source = null;
    onSelection(null);
  }

  Future<void> refresh() =>
      _manual((rev) => _load(rev, recovery: false), refresh: true);

  Future<void> selectQuality(
    LiveRoomDetail detail, {
    List<LivePlayQuality>? qualities,
    int? index,
  }) {
    if (index != null && (index < 0 || index >= (qualities?.length ?? 0))) {
      return Future.value();
    }
    return _manual(
      (rev) => PlaybackSource.resolve(
        site: site(),
        detail: detail,
        diagnostics: diagnostics,
        qualityLevel: qualityLevel,
        current: () => current(rev),
        previous: _source,
        qualities: qualities,
        qualityIndex: index,
      ),
    );
  }

  Future<void> selectLine(int index) async {
    final previous = _source;
    if (closed() ||
        previous == null ||
        index < 0 ||
        index >= previous.urls.length) {
      return;
    }
    final rev = ++_revision;
    _request?.cancel();
    _busy = true;
    _resetBudget();
    try {
      await _replace(rev, previous.selectLine(index));
    } finally {
      _finish(rev);
    }
  }

  Future<void> _manual(
    Future<PlaybackSource?> Function(int) resolve, {
    bool refresh = false,
  }) async {
    if (closed()) return;
    final rev = ++_revision;
    _request?.cancel();
    final request = _request = RequestContext();
    _busy = true;
    try {
      final next = await request.run(() => resolve(rev));
      if (!current(rev)) return;
      _resetBudget();
      if (refresh) _window.reset();
      if (next != null) await _replace(rev, next);
    } catch (error) {
      if (!current(rev) ||
          error is CoreError && error.kind == CoreErrorKind.cancelled) {
        return;
      }
      // The old source and chat remain usable until the replacement is ready.
      if (_source != null) onSelection(_source);
      onFailure(_message(error), initial: refresh && _source == null);
    } finally {
      _finish(rev);
    }
  }

  Future<PlaybackSource?> _load(
    int rev, {
    required bool recovery,
    int? targetLine,
  }) async {
    final provider = site();
    final detail = await diagnostics.measure(
      PlaybackStage.room,
      () => provider.getPlaybackDetail(roomId: roomId()),
    );
    RequestContext.current?.check();
    if (!current(rev)) return null;
    Future<void> notifyRoom() =>
        RequestContext.outsideRequest(() => onRoom(detail, recovery));
    if (!detail.status && !detail.isRecord) {
      _cancelError();
      _stopWatching();
      _source = null;
      _failed = false;
      onSelection(null);
      await notifyRoom();
      if (current(rev)) await stop();
      return null;
    }
    // Connect chat promptly on first entry. During refresh keep the current
    // room intact until all three provider stages have succeeded.
    final previous = _source;
    if (previous == null) await notifyRoom();
    if (!current(rev)) return null;
    final next = await PlaybackSource.resolve(
      site: provider,
      detail: detail,
      diagnostics: diagnostics,
      qualityLevel: qualityLevel,
      current: () => current(rev),
      previous: previous,
      targetLine: targetLine,
    );
    if (current(rev) && previous != null) await notifyRoom();
    return next;
  }

  Future<void> _replace(int rev, PlaybackSource next) async {
    if (!current(rev)) return;
    _stopWatching();
    _source = next;
    _retryLine = next.line;
    _failed = false;
    _cancelError();
    onSelection(next);
    try {
      await open();
    } catch (_) {
      if (current(rev)) terminal(PlaybackTerminal.error);
    }
  }

  /// Called from inside the native queue immediately before opening media.
  void opening() {
    _stopWatching();
    _failed = false;
    _firstPosition = null;
    _lastPosition = null;
    _cancelError();
    diagnostics.opened();
  }

  void _finish(int rev) {
    if (!current(rev)) return;
    _busy = false;
    _request = null;
    // A real EOF may arrive while opening or awaiting a manual refresh.
    if (_failed && !_exhausted && _source != null) unawaited(_recover(rev));
  }

  void nativeError({required bool douyu, required bool playingOrBuffering}) {
    if (closed() || ended || _exhausted || _errorTimer != null) return;
    final inProgress =
        douyu &&
        _source!.detail.status &&
        _lastPosition != null &&
        playingOrBuffering;
    _errorTimer = Timer(
      inProgress
          ? const Duration(seconds: 5)
          : const Duration(milliseconds: 750),
      () => terminal(PlaybackTerminal.error),
    );
  }

  void terminal(PlaybackTerminal reason) {
    if (closed() || ended || _exhausted) return;
    _cancelError();
    _stopWatching();
    _failed = true;
    diagnostics.terminal(reason);
    if (!_busy) unawaited(_recover(_revision));
  }

  void position(Duration value) {
    if (closed() || ended) return;
    final last = _lastPosition;
    if (last != null && value > last) {
      _advanced = true;
      _cancelError();
    }
    if (last == null || value < last) _firstPosition = value;
    _lastPosition = value;
    if (_attempts > 0 &&
        value - _firstPosition! >= const Duration(seconds: 10)) {
      _resetBudget();
    }
  }

  Future<void> _recover(int rev) async {
    _busy = true;
    try {
      while (current(rev) && _source != null && _failed && !_exhausted) {
        final active = _source!;
        final lines = active.urls.length;
        if (_attempts >= 6 || _attempts >= 2 * lines) {
          await _fail(rev, '播放失败，请刷新直播间重试');
          return;
        }
        await Future<void>.delayed(const Duration(milliseconds: 300));
        if (!current(rev)) return;
        if (!active.detail.isRecord && !_window.tryStart()) {
          await _fail(rev, '直播多次中断，已暂停自动重试，请手动刷新');
          return;
        }
        final advance = _lineAttempts >= 2;
        // A failed provider refresh has no replacement source, but the next
        // attempt must still follow the intended line, not jump back to line 0.
        final target =
            ((_retryLine ?? active.line) + (advance ? 1 : 0)) % lines;
        _retryLine = target;
        _lineAttempts = advance ? 1 : _lineAttempts + 1;
        _attempts++;
        diagnostics.recoveryAttempt();
        final request = _request = RequestContext();
        try {
          final next = await request.run(
            () => _load(rev, recovery: true, targetLine: target),
          );
          if (!current(rev) || next == null) return;
          await _replace(rev, next);
        } catch (error) {
          if (!current(rev)) return;
          if (error is CoreError && !error.retriable) {
            if (error.kind == CoreErrorKind.cancelled) {
              _failed = false;
              return;
            }
            await _fail(rev, _message(error));
            return;
          }
        }
      }
    } finally {
      _finish(rev);
    }
  }

  Future<void> _fail(int rev, String message) async {
    _exhausted = true;
    // A stall or decoder error may leave the native stream buffering even
    // after we stop retrying. Keep the selection for a manual line change.
    try {
      await stop();
    } catch (_) {
      // The command queue reports native errors. Still offer manual recovery.
    }
    if (current(rev)) onFailure(message, initial: false);
  }

  static String _message(Object error) {
    final kind = error is CoreError ? error.kind : null;
    return switch (kind) {
      CoreErrorKind.authRequired => '此播放源需要登录或访问权限',
      CoreErrorKind.rateLimited => '平台请求过于频繁，请稍后重试',
      CoreErrorKind.transport || CoreErrorKind.timeout => '网络连接失败，请检查网络后刷新',
      CoreErrorKind.offline => '主播已下播，请刷新直播间',
      CoreErrorKind.schemaChanged => '平台播放数据异常，请稍后刷新',
      CoreErrorKind.noPlayableSource => '没有可用播放线路，请换清晰度或刷新',
      _ => '读取播放源失败，请刷新重试',
    };
  }
}
