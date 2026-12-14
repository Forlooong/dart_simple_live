import 'dart:async';
import 'dart:collection';

import 'package:canvas_danmaku/canvas_danmaku.dart';
import 'package:flutter/material.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:media_kit/media_kit.dart';
import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_tv_app/app/constant.dart';
import 'package:simple_live_tv_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_tv_app/app/event_bus.dart';
import 'package:simple_live_tv_app/app/log.dart';
import 'package:simple_live_tv_app/app/sites.dart';
import 'package:simple_live_tv_app/app/utils.dart';
import 'package:simple_live_tv_app/models/db/follow_user.dart';
import 'package:simple_live_tv_app/models/db/history.dart';
import 'package:simple_live_tv_app/modules/live_room/player/player_controller.dart';
import 'package:simple_live_tv_app/services/db_service.dart';
import 'package:simple_live_tv_app/services/follow_user_service.dart';

class LiveRoomController extends PlayerController with WidgetsBindingObserver {
  final Site pSite;
  final String pRoomId;
  late LiveDanmaku liveDanmaku;
  LiveRoomController({required this.pSite, required this.pRoomId}) {
    rxSite = pSite.obs;
    rxRoomId = pRoomId.obs;
    liveDanmaku = site.liveSite.getDanmaku();
  }
  final FocusNode focusNode = FocusNode();
  late Rx<Site> rxSite;
  Site get site => rxSite.value;
  late Rx<String> rxRoomId;
  String get roomId => rxRoomId.value;

  Rx<LiveRoomDetail?> detail = Rx<LiveRoomDetail?>(null);
  var online = 0.obs;
  var followed = false.obs;
  var liveStatus = false.obs;
  final danmakuForeground = true.obs;
  final _pendingMessages = ListQueue<LiveMessage>();
  int _pendingBytes = 0;
  int droppedDanmakuMessages = 0;
  int? _pendingOnline;
  String? _pendingDiagnostic;
  int _roomGeneration = 0;
  int _loadId = 0;
  bool _playbackInBackground = false;
  bool _pausedForBackground = false;
  RequestContext? _chatRequest;

  bool _isCurrentRoom(int generation) =>
      !_closing && !playerClosing && generation == _roomGeneration;

  late final PlaybackSession _playback = PlaybackSession(
    site: () => site.liveSite,
    roomId: () => roomId,
    closed: () => _closing || playerClosing,
    qualityLevel: getQualityLevel,
    diagnostics: playbackDiagnostics,
    onRoom: _acceptRoom,
    onSelection: _displaySelection,
    open: initPlaylist,
    stop: () {
      final rev = _playback.revision;
      return runPlayerCommand(() async {
        if (_playback.current(rev)) await _stopPlayback();
      });
    },
    onFailure: (message, {required initial}) {
      errorMsg.value = message;
      showPlaybackFailure();
    },
  );

  void _displaySelection(PlaybackSource? source) {
    currentQuality = source?.qualityIndex ?? -1;
    currentQualityInfo.value = source?.quality.quality ?? '';
    currentLineIndex = source?.line ?? -1;
    currentLineInfo.value = source == null ? '' : '线路${currentLineIndex + 1}';
    playHeaders = source?.headers;
    qualites.value = [...?source?.qualities];
    playUrls.value = [...?source?.urls];
    errorMsg.value = '';
  }

  int get mediaErrorRetryCount => _playback.lineAttempts;

  bool _closing = false;
  bool _watchRegistered = false;
  bool _danmakuReady = false;
  int _danmakuGeneration = 0;
  Timer? _messageFlushTimer;
  Timer? _clockTimer;
  Worker? _danmakuVisibilityWorker;
  Worker? _filterRulesWorker;
  int _filterRevision = 0;
  bool _filterUpdating = false;

  bool get danmakuEnabled =>
      showDanmakuState.value && danmakuForeground.value && !_closing;

  int _messageBytes(LiveMessage message) =>
      (message.message.length + message.userName.length) * 2 + 128;

  void _clearPendingMessages() {
    _pendingMessages.clear();
    _pendingBytes = 0;
  }

  void _invalidateMessages() {
    ++_filterRevision;
    _filterUpdating = false;
    _messageFlushTimer?.cancel();
    _messageFlushTimer = null;
    _clearPendingMessages();
    _pendingOnline = null;
    _pendingDiagnostic = null;
  }

  void _scheduleMessageFlush() {
    if (_messageFlushTimer != null ||
        isBackground ||
        _closing ||
        _filterUpdating) {
      return;
    }
    final generation = _roomGeneration;
    _messageFlushTimer = Timer(const Duration(milliseconds: 50), () {
      _messageFlushTimer = null;
      if (_closing ||
          generation != _roomGeneration ||
          isBackground ||
          _filterUpdating) {
        return;
      }
      if (liveStatus.value && danmakuEnabled) {
        addDanmaku(
          _pendingMessages
              .map(
                (message) => DanmakuContentItem(
                  message.message,
                  color: Color.fromARGB(
                    255,
                    message.color.r,
                    message.color.g,
                    message.color.b,
                  ),
                ),
              )
              .toList(growable: false),
        );
      }
      _clearPendingMessages();
      if (_pendingOnline != null) {
        online.value = _pendingOnline!;
        _pendingOnline = null;
      }
      if (_pendingDiagnostic != null) {
        SmartDialog.showToast(_pendingDiagnostic!);
        _pendingDiagnostic = null;
      }
    });
  }

  /// 清晰度数据
  RxList<LivePlayQuality> qualites = RxList<LivePlayQuality>();

  /// 当前清晰度
  var currentQuality = -1;
  var currentQualityInfo = "".obs;

  /// 线路数据
  RxList<String> playUrls = RxList<String>();

  Map<String, String>? playHeaders;

  /// 当前线路
  var currentLineIndex = -1;
  var currentLineInfo = "".obs;

  /// 是否处于后台
  var isBackground = false;

  var datetime = "00:00".obs;

  void initTimer() {
    _clockTimer?.cancel();
    _clockTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      var now = DateTime.now();
      datetime.value =
          "${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}";
    });
  }

  /// 双击退出Flag
  bool doubleClickExit = false;

  /// 双击退出Timer
  Timer? doubleClickTimer;

  @override
  void onInit() {
    WidgetsBinding.instance.addObserver(this);
    if (Get.isRegistered<FollowUserService>()) {
      FollowUserService.instance.beginWatching();
      _watchRegistered = true;
    }
    initTimer();
    showDanmakuState.value = AppSettingsController.instance.danmuEnable.value;
    followed.value = DBService.instance.getFollowExist("${site.id}_$roomId");

    loadData();

    super.onInit();
  }

  void refreshRoom() => unawaited(loadData());

  void _stopDanmaku() {
    ++_danmakuGeneration;
    _chatRequest?.cancel();
    _chatRequest = null;
    unawaited(
      liveDanmaku.stop().catchError((Object error) {
        Log.w('弹幕关闭失败：${error.runtimeType}');
      }),
    );
  }

  /// 初始化弹幕接收事件
  void initDanmau() {
    _danmakuReady = false;
    _danmakuVisibilityWorker ??= ever<bool>(showDanmakuState, (visible) {
      danmakuController?.setEnabled(danmakuEnabled);
      if (!visible) {
        _clearPendingMessages();
        danmakuController?.clear();
      }
    });
    final generation = _roomGeneration;
    final danmakuGeneration = ++_danmakuGeneration;
    bool isCurrent() =>
        _isCurrentRoom(generation) && danmakuGeneration == _danmakuGeneration;
    liveDanmaku.onReady = () {
      if (!isCurrent()) return;
      if (_danmakuReady) {
        _invalidateMessages();
        unawaited(_updateDanmakuFilter());
      }
      _danmakuReady = true;
    };
    liveDanmaku.onMessage = (message) {
      if (isCurrent()) onWSMessage(message);
    };
    liveDanmaku.onMessages = (batch) {
      if (!isCurrent()) return;
      for (final message in batch) {
        onWSMessage(message);
      }
    };
    liveDanmaku.onDiagnostic = (diagnostic) {
      if (!isCurrent()) return;
      _reportDanmakuDiagnostic(diagnostic);
    };
    _filterRulesWorker ??= ever<Set<String>>(
      AppSettingsController.instance.shieldList,
      (_) => _updateDanmakuFilter(),
    );
    unawaited(_updateDanmakuFilter());
  }

  Future<void> _updateDanmakuFilter() async {
    final generation = _roomGeneration;
    final revision = ++_filterRevision;
    _filterUpdating = true;
    _messageFlushTimer?.cancel();
    _messageFlushTimer = null;
    final rules = AppSettingsController.instance.shieldList.map((text) {
      final regex = Utils.isRegexFormat(text);
      return DanmakuFilterRule(
        text: regex ? Utils.removeRegexFormat(text) : text,
        regex: regex,
      );
    }).toList(growable: false);
    try {
      await liveDanmaku.updateFilterRules(rules);
      if (_closing ||
          generation != _roomGeneration ||
          revision != _filterRevision) {
        return;
      }
      final pending = _pendingMessages.toList(growable: false);
      final accepted = await liveDanmaku.refilterMessages(pending);
      if (_closing ||
          generation != _roomGeneration ||
          revision != _filterRevision) {
        return;
      }
      final rejected = pending.toSet()..removeAll(accepted);
      _pendingMessages.removeWhere(rejected.contains);
      _pendingBytes = _pendingMessages.fold(
          0, (sum, message) => sum + _messageBytes(message));
    } catch (error) {
      if (!_closing &&
          generation == _roomGeneration &&
          revision == _filterRevision) {
        _clearPendingMessages();
        _reportDanmakuDiagnostic('弹幕过滤规则加载失败：$error');
      }
    } finally {
      if (!_closing &&
          generation == _roomGeneration &&
          revision == _filterRevision) {
        _filterUpdating = false;
        _scheduleMessageFlush();
      }
    }
  }

  void _reportDanmakuDiagnostic(String diagnostic) {
    Log.w(diagnostic);
    _pendingDiagnostic =
        diagnostic.length > 4096 ? diagnostic.substring(0, 4096) : diagnostic;
    _scheduleMessageFlush();
  }

  /// 接收到WebSocket信息
  void onWSMessage(LiveMessage msg) {
    if (_closing) return;
    if (msg.type == LiveMessageType.chat) {
      // 关键词屏蔽检查
      if (!liveStatus.value || !danmakuEnabled) {
        return;
      }

      final bytes = _messageBytes(msg);
      if (bytes > 1024 * 1024) {
        droppedDanmakuMessages++;
        return;
      }
      _pendingMessages.addLast(msg);
      _pendingBytes += bytes;
      while (_pendingMessages.length > 200 || _pendingBytes > 1024 * 1024) {
        _pendingBytes -= _messageBytes(_pendingMessages.removeFirst());
        droppedDanmakuMessages++;
      }
      _scheduleMessageFlush();
    } else if (msg.type == LiveMessageType.online) {
      _pendingOnline = msg.data;
      _scheduleMessageFlush();
    } else if (msg.type == LiveMessageType.superChat) {
      //superChats.add(msg.data);
    }
  }

  /// A failed refresh keeps the current video, room metadata and chat alive.
  Future<void> loadData() async {
    if (_closing || playerClosing) return;
    final load = ++_loadId;
    pageLoadding.value = true;
    try {
      SmartDialog.showLoading(msg: "");
      await _playback.refresh();
    } finally {
      if (load == _loadId && !playerClosing) {
        SmartDialog.dismiss(status: SmartStatus.loading);
        pageLoadding.value = false;
      }
    }
  }

  Future<void> _acceptRoom(LiveRoomDetail room, bool recovery) async {
    final previous = detail.value;
    final generation = recovery ? _roomGeneration : ++_roomGeneration;
    final oldChat = previous?.danmakuData;
    final newChat = room.danmakuData;
    final newBroadcast =
        newChat is DouyinDanmakuArgs &&
        newChat.roomId.isNotEmpty &&
        (oldChat is! DouyinDanmakuArgs || oldChat.roomId != newChat.roomId);
    final playable = room.status || room.isRecord;
    final reconnect = !recovery || newBroadcast || !playable;
    if (reconnect) {
      if (previous != null) _stopDanmaku();
      _invalidateMessages();
      danmakuController?.clear();
    }
    detail.value = room;
    online.value = room.online;
    liveStatus.value = playable;
    if (!recovery) {
      if (!_isCurrentRoom(generation)) return;
      addHistory();
      if (room.isRecord) SmartDialog.showToast("当前主播未开播，正在轮播录像");
    }
    if (reconnect &&
        (room.status || (!recovery && site.id != Constant.kDouyin))) {
      initDanmau();
      unawaited(_startDanmaku(generation, room));
    }
  }

  Future<int> getQualityLevel() async =>
      AppSettingsController.instance.qualityLevel.value;

  Future<void> _startDanmaku(int generation, LiveRoomDetail room) async {
    final chatGeneration = _danmakuGeneration;
    final chat = liveDanmaku;
    final siteApi = site.liveSite;
    _chatRequest?.cancel();
    final request = _chatRequest = RequestContext();
    bool current() =>
        _isCurrentRoom(generation) &&
        chatGeneration == _danmakuGeneration &&
        identical(chat, liveDanmaku);
    try {
      final args = await request.run(() => siteApi.getDanmakuArgs(room));
      if (current() && args != null) await chat.start(args);
    } catch (error) {
      if (current()) {
        Log.w('弹幕启动失败：${error.runtimeType}');
        _reportDanmakuDiagnostic('弹幕暂时不可用，请刷新直播间重试');
      }
    } finally {
      if (identical(_chatRequest, request)) _chatRequest = null;
    }
  }

  Future<void> getPlayQualites([int? generation]) async {
    final room = detail.value;
    if (room == null || !_isCurrentRoom(generation ?? _roomGeneration)) return;
    await _playback.selectQuality(room);
  }

  Future<void> getPlayUrl([int? index]) async {
    final room = detail.value;
    if (room == null || playerClosing) return;
    await _playback.selectQuality(
      room,
      qualities: qualites.toList(),
      index: index ?? currentQuality,
    );
  }

  void changePlayLine(int index) => unawaited(_playback.selectLine(index));

  Future<void> initPlaylist() async {
    final source = _playback.source;
    final rev = _playback.revision;
    if (source == null || !_playback.current(rev)) return;
    final media = Media(source.url(), httpHeaders: source.headers);
    await runPlayerCommand(() async {
      if (!_playback.current(rev)) return;
      await initializePlayer();
      if (!_playback.current(rev)) return;
      _playback.opening();
      final play =
          !(_playbackInBackground &&
              AppSettingsController.instance.playerAutoPause.value);
      _pausedForBackground = false;
      await playbackDiagnostics.measure(
        PlaybackStage.open,
        () => player.open(media, play: play),
      );
      if (_playback.current(rev)) {
        _pausedForBackground = !play;
        _playback.playing(
          play && (player.state.playing || player.state.buffering),
        );
      }
    });
  }

  @override
  void mediaEnd() {
    if (playerClosing || _playback.ended) return;
    super.mediaEnd();
    _playback.terminal(PlaybackTerminal.eof);
  }

  @override
  void mediaError(String error) {
    if (playerClosing || _playback.ended) return;
    _playback.nativeError(
      douyu: site.id == Constant.kDouyu,
      playingOrBuffering: player.state.playing || player.state.buffering,
    );
  }

  @override
  void mediaPlaying(bool playing) => _playback.playing(playing);

  @override
  void mediaPosition(Duration position) => _playback.position(position);

  void showPlaybackFailure() {
    SmartDialog.showToast(errorMsg.value);
  }

  @override
  Future<void> closePlayer() {
    if (!playerClosing) _stopDanmaku();
    if (!playerClosing) _playback.invalidate();
    return super.closePlayer();
  }

  /// 添加历史记录
  void addHistory() {
    if (detail.value == null) {
      return;
    }
    var id = "${site.id}_$roomId";
    var history = DBService.instance.getHistory(id);
    if (history != null) {
      history.updateTime = DateTime.now();
    }
    history ??= History(
      id: id,
      roomId: roomId,
      siteId: site.id,
      userName: detail.value?.userName ?? "",
      face: detail.value?.userAvatar ?? "",
      updateTime: DateTime.now(),
    );

    DBService.instance.addOrUpdateHistory(history);
  }

  /// 关注用户
  void followUser() {
    if (detail.value == null) {
      return;
    }
    var id = "${site.id}_$roomId";
    DBService.instance.addFollow(
      FollowUser(
        id: id,
        roomId: roomId,
        siteId: site.id,
        userName: detail.value?.userName ?? "",
        face: detail.value?.userAvatar ?? "",
        addTime: DateTime.now(),
      ),
    );
    followed.value = true;
    EventBus.instance.emit(Constant.kUpdateFollow, id);
    SmartDialog.showToast("已关注");
  }

  /// 取消关注用户
  void removeFollowUser() async {
    if (detail.value == null) {
      return;
    }
    // if (!await Utils.showAlertDialog("确定要取消关注该用户吗？", title: "取消关注")) {
    //   return;
    // }

    var id = "${site.id}_$roomId";
    DBService.instance.deleteFollow(id);
    followed.value = false;
    EventBus.instance.emit(Constant.kUpdateFollow, id);
    SmartDialog.showToast("已取消关注");
  }

  Future<void> resetRoom(Site site, String roomId) async {
    if (_closing || (this.site == site && this.roomId == roomId)) {
      return;
    }

    rxSite.value = site;
    rxRoomId.value = roomId;
    final generation = ++_roomGeneration;
    _playback.invalidate();
    detail.value = null;
    liveStatus.value = false;
    online.value = 0;
    _invalidateMessages();

    // 清除全部消息
    _stopDanmaku();

    danmakuController?.clear();

    // 重新设置LiveDanmaku
    liveDanmaku = site.liveSite.getDanmaku();

    // Stop and subsequent open use the same native queue.
    try {
      await runPlayerCommand(() async {
        if (_isCurrentRoom(generation)) await _stopPlayback();
      });
      if (!_isCurrentRoom(generation)) return;
      await loadData();
    } catch (error) {
      if (!_isCurrentRoom(generation)) return;
      errorMsg.value = '切换直播间失败，请刷新重试';
      showPlaybackFailure();
    }
  }

  void nextChannel() {
    //读取正在直播的频道
    var liveChannels = FollowUserService.instance.livingList;
    if (liveChannels.isEmpty) {
      SmartDialog.showToast("没有正在直播的频道");
      return;
    }
    var index = liveChannels.indexWhere(
      (element) => element.id == "${site.id}_$roomId",
    );
    // if (index == -1) {
    //   //当前频道不在列表中

    //   return;
    // }
    index += 1;
    if (index >= liveChannels.length) {
      index = 0;
    }
    var nextChannel = liveChannels[index];

    resetRoom(Sites.allSites[nextChannel.siteId]!, nextChannel.roomId);
  }

  void prevChannel() {
    //读取正在直播的频道
    var liveChannels = FollowUserService.instance.livingList;
    if (liveChannels.isEmpty) {
      SmartDialog.showToast("没有正在直播的频道");
      return;
    }
    var index = liveChannels.indexWhere(
      (element) => element.id == "${site.id}_$roomId",
    );
    // if (index == -1) {
    //   //当前频道不在列表中

    //   return;
    // }
    index -= 1;
    if (index < 0) {
      index = liveChannels.length - 1;
    }
    var nextChannel = liveChannels[index];

    resetRoom(Sites.allSites[nextChannel.siteId]!, nextChannel.roomId);
  }

  Future<void> _stopPlayback() async {
    await player.stop();
    _pausedForBackground = false;
  }

  void _updatePlaybackLifecycle(AppLifecycleState state) {
    final background =
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached;
    if ((!background && state != AppLifecycleState.resumed) ||
        _playbackInBackground == background) {
      return;
    }
    _playbackInBackground = background;
    unawaited(
      runPlayerCommand(() async {
        if (_playbackInBackground != background) return;
        if (background) {
          if (AppSettingsController.instance.playerAutoPause.value &&
              player.state.playing) {
            _playback.playing(false);
            await player.pause();
            _pausedForBackground = true;
          }
        } else if (_pausedForBackground) {
          _pausedForBackground = false;
          // play() seeks completed media back to zero. Recovery opens a fresh
          // source when the previous stream has already ended.
          if (!player.state.completed && !_playback.ended) {
            await player.play();
          }
        }
      }),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (_closing || playerClosing) return;
    _updatePlaybackLifecycle(state);

    final background = !isDanmakuViewVisible(state);
    if (isBackground == background) return;
    if (background) {
      Log.d("进入后台");
      danmakuController?.clear();
      isBackground = true;
      danmakuForeground.value = false;
      danmakuController?.setEnabled(false);
      _messageFlushTimer?.cancel();
      _messageFlushTimer = null;
      _clearPendingMessages();
    } else {
      Log.d("返回前台");
      isBackground = false;
      danmakuForeground.value = true;
      danmakuController?.setEnabled(danmakuEnabled);
      _scheduleMessageFlush();
    }
  }

  @override
  void onClose() {
    if (_closing) return;
    _closing = true;
    ++_roomGeneration;
    danmakuForeground.value = false;
    _invalidateMessages();
    _clockTimer?.cancel();
    doubleClickTimer?.cancel();
    _danmakuVisibilityWorker?.dispose();
    _filterRulesWorker?.dispose();
    SmartDialog.dismiss(status: SmartStatus.loading);
    WidgetsBinding.instance.removeObserver(this);
    if (_watchRegistered && Get.isRegistered<FollowUserService>()) {
      FollowUserService.instance.endWatching();
      _watchRegistered = false;
    }
    focusNode.dispose();
    danmakuController?.clear();
    danmakuController = null;
    super.onClose();
  }
}
