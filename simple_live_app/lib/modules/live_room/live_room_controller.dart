import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:media_kit/media_kit.dart';
import 'package:canvas_danmaku/canvas_danmaku.dart';
import 'package:share_plus/share_plus.dart';
import 'package:simple_live_app/app/app_style.dart';
import 'package:simple_live_app/app/constant.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/app/event_bus.dart';
import 'package:simple_live_app/app/log.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/app/utils.dart';
import 'package:simple_live_app/models/db/follow_user.dart';
import 'package:simple_live_app/models/db/history.dart';
import 'package:simple_live_app/modules/live_room/player/player_controller.dart';
import 'package:simple_live_app/modules/live_room/chat_message_buffer.dart';
import 'package:simple_live_app/modules/settings/danmu_settings_page.dart';
import 'package:simple_live_app/services/db_service.dart';
import 'package:simple_live_app/services/follow_service.dart';
import 'package:simple_live_app/widgets/desktop_refresh_button.dart';
import 'package:simple_live_app/widgets/follow_user_item.dart';
import 'package:simple_live_core/simple_live_core.dart';
import 'package:url_launcher/url_launcher_string.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

class LiveRoomController extends PlayerController with WidgetsBindingObserver {
  final Site pSite;
  final String pRoomId;
  late LiveDanmaku liveDanmaku;
  LiveRoomController({required this.pSite, required this.pRoomId}) {
    rxSite = pSite.obs;
    rxRoomId = pRoomId.obs;
    liveDanmaku = site.liveSite.getDanmaku();
    // 抖音应该默认是竖屏的
    if (site.id == "douyin") {
      isVertical.value = true;
    }
  }

  late Rx<Site> rxSite;
  Site get site => rxSite.value;
  late Rx<String> rxRoomId;
  String get roomId => rxRoomId.value;

  Rx<LiveRoomDetail?> detail = Rx<LiveRoomDetail?>(null);
  var online = 0.obs;
  var followed = false.obs;
  var liveStatus = false.obs;
  RxList<LiveSuperChatMessage> superChats = RxList<LiveSuperChatMessage>();

  /// 滚动控制
  final ScrollController scrollController = ScrollController();

  /// 聊天信息
  RxList<LiveMessage> messages = RxList<LiveMessage>();
  final ChatMessageBuffer _chatBuffer = ChatMessageBuffer();
  Timer? _messageFlushTimer;
  Worker? _danmakuVisibilityWorker;
  Worker? _giftVisibilityWorker;
  final giftOverlay = Rxn<LiveGiftMessage>();
  Timer? _giftTimer;
  Worker? _filterRulesWorker;
  bool _filterUpdating = false;
  int _filterRevision = 0;
  int? _pendingOnline;
  final _pendingSuperChats = <LiveSuperChatMessage>[];
  int _pendingSuperChatBytes = 0;
  bool _superChatOverflowed = false;
  bool _chatChanged = false;
  bool _scrollScheduled = false;
  bool _watchRegistered = false;
  bool _danmakuReady = false;
  int _danmakuGeneration = 0;
  final danmakuForeground = true.obs;

  bool get danmakuEnabled =>
      showDanmakuState.value && danmakuForeground.value && !playerClosing;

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

  /// 退出倒计时
  var countdown = 60.obs;

  Timer? autoExitTimer;

  /// 设置的自动关闭时间（分钟）
  var autoExitMinutes = 60.obs;

  ///是否延迟自动关闭
  var delayAutoExit = false.obs;

  /// 是否启用自动关闭
  var autoExitEnable = false.obs;

  /// 是否禁用自动滚动聊天栏
  /// - 当用户向上滚动聊天栏时，不再自动滚动
  var disableAutoScroll = false.obs;

  /// 是否处于后台
  var isBackground = false;

  /// 直播间加载失败
  var loadError = false.obs;
  Object? error;
  StackTrace? errorStack;

  int _roomGeneration = 0;
  int _loadId = 0;
  bool _playbackInBackground = false;
  bool _pausedByController = false;
  final manuallyPaused = false.obs;
  RequestContext? _chatRequest;

  bool _isCurrentRoom(int generation) =>
      !playerClosing && generation == _roomGeneration;

  late final PlaybackSession _playback = PlaybackSession(
    site: () => site.liveSite,
    roomId: () => roomId,
    closed: () => playerClosing,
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
      if (initial) {
        error = message;
        loadError.value = true;
        return;
      }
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

  // 开播时长状态变量
  var liveDuration = "00:00:00".obs;
  Timer? _liveDurationTimer;
  RequestContext? _durationRequest;

  @override
  void onInit() {
    WidgetsBinding.instance.addObserver(this);
    if (Get.isRegistered<FollowService>()) {
      FollowService.instance.beginWatching();
      _watchRegistered = true;
    }
    if (FollowService.instance.followList.isEmpty) {
      FollowService.instance.loadData();
    }
    initAutoExit();
    showDanmakuState.value = AppSettingsController.instance.danmuEnable.value;
    followed.value = DBService.instance.getFollowExist("${site.id}_$roomId");
    loadData();

    scrollController.addListener(scrollListener);

    _giftVisibilityWorker = ever<bool>(AppSettingsController.instance.showGifts, (enabled) {
      if (!enabled) _clearGiftOverlay();
    });
    super.onInit();
  }

  void scrollListener() {
    if (scrollController.position.userScrollDirection ==
        ScrollDirection.forward) {
      freezeChatHistory();
    }
  }

  /// The visible RxList is already a bounded copy; stop publishing into it.
  void freezeChatHistory() {
    disableAutoScroll.value = true;
  }

  void showLatestMessages() {
    if (playerClosing) return;
    disableAutoScroll.value = false;
    if (_filterUpdating || isBackground) {
      _chatChanged = true;
      return;
    }
    messages.value = _chatBuffer.latest.toList();
    _chatBuffer.markPublished();
    _chatChanged = false;
    _scheduleChatScroll();
  }

  void _scheduleChatScroll() {
    if (_scrollScheduled || isBackground || disableAutoScroll.value) return;
    _scrollScheduled = true;
    final generation = _roomGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollScheduled = false;
      if (_isCurrentRoom(generation) && !isBackground) chatScrollToBottom();
    });
  }

  void _scheduleMessageFlush() {
    if (_messageFlushTimer != null ||
        isBackground ||
        playerClosing ||
        _filterUpdating) {
      return;
    }
    final generation = _roomGeneration;
    _messageFlushTimer = Timer(const Duration(milliseconds: 50), () {
      _messageFlushTimer = null;
      if (!_isCurrentRoom(generation) || isBackground || _filterUpdating) {
        return;
      }
      final batch = _chatBuffer.takeOverlay();
      if (_chatChanged && !disableAutoScroll.value) {
        messages.value = _chatBuffer.latest.toList();
        _scheduleChatScroll();
      }
      if (!disableAutoScroll.value) _chatBuffer.clearPending();
      _chatChanged = false;
      if (liveStatus.value && danmakuEnabled) {
        addDanmaku(batch
            .map((message) => DanmakuContentItem(
                  message.message,
                  color: Color.fromARGB(
                      255, message.color.r, message.color.g, message.color.b),
                ))
            .toList(growable: false));
      }
      if (_pendingOnline != null) {
        online.value = _pendingOnline!;
        _pendingOnline = null;
      }
      if (_pendingSuperChats.isNotEmpty) {
        final now = DateTime.now();
        final visible = superChats
            .where((message) => message.endTime.isAfter(now))
            .toList();
        var bytes =
            visible.fold(0, (sum, message) => sum + _superChatBytes(message));
        for (final message in _pendingSuperChats) {
          if (!message.endTime.isAfter(now)) continue;
          final messageBytes = _superChatBytes(message);
          if (bytes + messageBytes > 1024 * 1024) {
            _handleSuperChatOverflow();
            break;
          }
          visible.add(message);
          bytes += messageBytes;
        }
        superChats.value = visible;
        _pendingSuperChats.clear();
        _pendingSuperChatBytes = 0;
      }
    });
  }

  void _queueChat(LiveMessage message, {bool overlay = true}) {
    if (_chatBuffer.add(message,
        overlay: overlay && liveStatus.value && danmakuEnabled,
        filter: overlay)) {
      _chatChanged = true;
      _scheduleMessageFlush();
    }
  }

  void _invalidateMessageBatch({bool clearHistory = false}) {
    _clearGiftOverlay();
    ++_filterRevision;
    _filterUpdating = false;
    _messageFlushTimer?.cancel();
    _messageFlushTimer = null;
    _chatBuffer.discardUnpublished();
    _pendingOnline = null;
    _pendingSuperChats.clear();
    _pendingSuperChatBytes = 0;
    _superChatOverflowed = false;
    if (clearHistory) {
      _chatBuffer.clear();
      messages.clear();
      _chatChanged = false;
      disableAutoScroll.value = false;
    }
  }

  /// 初始化自动关闭倒计时
  void initAutoExit() {
    if (AppSettingsController.instance.autoExitEnable.value) {
      autoExitEnable.value = true;
      autoExitMinutes.value =
          AppSettingsController.instance.autoExitDuration.value;
      setAutoExit();
    } else {
      autoExitMinutes.value =
          AppSettingsController.instance.roomAutoExitDuration.value;
    }
  }

  void setAutoExit() {
    autoExitTimer?.cancel();
    autoExitTimer = null;
    if (!autoExitEnable.value || playerClosing) return;
    countdown.value = autoExitMinutes.value * 60;
    autoExitTimer = Timer.periodic(const Duration(seconds: 1), (timer) async {
      countdown.value -= 1;
      if (countdown.value > 0) return;

      timer.cancel();
      late final Timer graceTimer;
      graceTimer = Timer(
        const Duration(seconds: 10),
        () => unawaited(_exitWhenDue(graceTimer)),
      );
      autoExitTimer = graceTimer;
      final delay = await Utils.showAlertDialog(
        "定时关闭已到时,是否延迟关闭?",
        title: "延迟关闭",
        confirm: "延迟",
        cancel: "关闭",
        selectable: true,
      );
      if (playerClosing || autoExitTimer != graceTimer) return;
      graceTimer.cancel();
      delayAutoExit.value = delay;
      if (delay) {
        showAutoExitSheet();
        setAutoExit();
      } else {
        await _exitWhenDue(graceTimer);
      }
    });
  }

  Future<void> _exitWhenDue(Timer timer) async {
    if (playerClosing || autoExitTimer != timer) return;
    try {
      await WakelockPlus.disable();
    } catch (error) {
      Log.logPrint(error);
    }
    if (playerClosing || autoExitTimer != timer) return;
    autoExitTimer = null;
    if (Platform.isIOS) {
      // Stop the stream even if the confirmation dialog is still on top.
      final closing = closePlayer();
      Get.until((route) => route.isFirst);
      await closing;
      return;
    }
    Log.i("定时关闭应用");
    exit(0);
  }
  // 弹窗逻辑

  void refreshRoom() => unawaited(loadData());

  /// 聊天栏始终滚动到底部
  void chatScrollToBottom() {
    if (scrollController.hasClients) {
      // 如果手动上拉过，就不自动滚动到底部
      if (disableAutoScroll.value) {
        return;
      }
      scrollController.jumpTo(scrollController.position.maxScrollExtent);
    }
  }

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
        _chatBuffer.discardOverlay();
        danmakuController?.clear();
      }
    });
    final generation = _roomGeneration;
    final danmakuGeneration = ++_danmakuGeneration;
    bool isCurrent() =>
        _isCurrentRoom(generation) && danmakuGeneration == _danmakuGeneration;
    _filterRulesWorker ??= ever<Set<String>>(
      AppSettingsController.instance.shieldList,
      (_) => _updateDanmakuFilter(),
    );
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
      if (isCurrent()) addSysMsg(diagnostic);
    };
    liveDanmaku.onClose = (message) {
      if (isCurrent()) onWSClose(message);
    };
    liveDanmaku.onReady = () {
      if (isCurrent()) onWSReady();
    };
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
      if (!_isCurrentRoom(generation) || revision != _filterRevision) return;
      final pending = _chatBuffer.unfilteredPending;
      final accepted = await liveDanmaku.refilterMessages(pending);
      if (!_isCurrentRoom(generation) || revision != _filterRevision) return;
      _chatBuffer.applyFilterResult(pending, accepted);
      _chatChanged = true;
    } catch (error) {
      if (_isCurrentRoom(generation) && revision == _filterRevision) {
        _chatBuffer.applyFilterResult(_chatBuffer.unfilteredPending, const []);
        _chatChanged = true;
        addSysMsg('弹幕过滤规则加载失败：$error');
      }
    } finally {
      if (_isCurrentRoom(generation) && revision == _filterRevision) {
        _filterUpdating = false;
        _scheduleMessageFlush();
      }
    }
  }

  /// 接收到WebSocket信息
  void onWSMessage(LiveMessage msg) {
    if (playerClosing) return;
    if (msg.type == LiveMessageType.chat) {
      // 关键词屏蔽检查
      _queueChat(msg);
    } else if (msg.type == LiveMessageType.online) {
      _pendingOnline = msg.data;
      _scheduleMessageFlush();
    } else if (msg.type == LiveMessageType.gift && msg.data is LiveGiftMessage) {
      if (AppSettingsController.instance.showGifts.value) {
        _queueChat(msg, overlay: false);
        _showGift(msg.data as LiveGiftMessage);
      }
    } else if (msg.type == LiveMessageType.superChat) {
      _queueSuperChat(msg.data as LiveSuperChatMessage);
    }
  }

  void _showGift(LiveGiftMessage gift) {
    final previous = giftOverlay.value;
    if (previous == null) {
      giftOverlay.value = gift;
      _giftTimer = Timer(const Duration(seconds: 3), _clearGiftOverlay);
    } else if (gift.comboId.isNotEmpty &&
        gift.comboId == previous.comboId &&
        gift.sender == previous.sender &&
        (gift.itemId > 0 && gift.itemId == previous.itemId ||
            gift.name == previous.name)) {
      giftOverlay.value = previous.mergeCombo(gift);
    }
  }

  void _clearGiftOverlay() {
    _giftTimer?.cancel();
    _giftTimer = null;
    giftOverlay.value = null;
  }

  int _superChatBytes(LiveSuperChatMessage message) =>
      (message.userName.length +
              message.message.length +
              message.face.length +
              message.backgroundColor.length +
              message.backgroundBottomColor.length) *
          2 +
      256;

  void _handleSuperChatOverflow() {
    if (_superChatOverflowed) return;
    _superChatOverflowed = true;
    addSysMsg('醒目留言队列已达上限，弹幕连接已停止，请刷新直播间');
    _stopDanmaku();
  }

  void _queueSuperChat(LiveSuperChatMessage message) {
    if (_superChatOverflowed || !message.endTime.isAfter(DateTime.now())) {
      return;
    }
    final bytes = _superChatBytes(message);
    if (_pendingSuperChatBytes + bytes > 1024 * 1024) {
      _handleSuperChatOverflow();
      return;
    }
    _pendingSuperChats.add(message);
    _pendingSuperChatBytes += bytes;
    _scheduleMessageFlush();
  }

  /// 添加一条系统消息
  void addSysMsg(String msg) {
    if (playerClosing) return;
    _queueChat(
      LiveMessage(
        type: LiveMessageType.chat,
        userName: "LiveSysMessage",
        message: msg,
        color: LiveMessageColor.white,
      ),
      overlay: false,
    );
  }

  /// 接收到WebSocket关闭信息
  void onWSClose(String msg) {
    addSysMsg(msg);
  }

  /// WebSocket准备就绪
  void onWSReady() {
    if (_danmakuReady) {
      _invalidateMessageBatch();
      unawaited(_updateDanmakuFilter());
    }
    _danmakuReady = true;
    addSysMsg("弹幕服务器连接正常");
  }

  /// A failed refresh keeps the current video, room metadata and chat alive.
  Future<void> loadData() async {
    if (playerClosing) return;
    final load = ++_loadId;
    loadError.value = false;
    error = null;
    errorStack = null;
    addSysMsg("正在读取直播间信息");
    try {
      SmartDialog.showLoading(msg: "");
      await _playback.refresh();
    } finally {
      if (load == _loadId && !playerClosing) {
        SmartDialog.dismiss(status: SmartStatus.loading);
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
      _invalidateMessageBatch();
      superChats.clear();
      danmakuController?.clear();
    }
    detail.value = room;
    online.value = room.online;
    liveStatus.value = playable;
    if (!recovery ||
        newBroadcast ||
        room.showTime != previous?.showTime ||
        room.status != previous?.status) {
      startLiveDurationTimer();
    }
    if (!recovery) {
      if (site.id == Constant.kDouyin) {
        // 1.6.0之前收藏的WebRid
        // 1.6.0收藏的RoomID
        // 1.6.0之后改回WebRid
        if (detail.value!.roomId != roomId) {
          var oldId = roomId;
          rxRoomId.value = detail.value!.roomId;
          if (followed.value) {
            final oldFollowId = "${site.id}_$oldId";
            final newFollowId = "${site.id}_$roomId";
            final oldFollow = DBService.instance.followBox.get(oldFollowId);
            final existingFollow =
                DBService.instance.followBox.get(newFollowId);
            // 先保存新 ID，避免迁移失败时丢失原关注及开播提醒选择。
            await DBService.instance.addFollow(
              FollowUser(
                id: newFollowId,
                roomId: roomId,
                siteId: site.id,
                userName: detail.value!.userName,
                face: detail.value!.userAvatar,
                addTime: oldFollow?.addTime ??
                    existingFollow?.addTime ??
                    DateTime.now(),
                tag: oldFollow?.tag ?? existingFollow?.tag ?? "全部",
                notifyLive: (oldFollow?.notifyLive ?? false) ||
                    (existingFollow?.notifyLive ?? false),
              ),
            );
            // 标签另外保存关注 ID，也需要一同迁移。
            for (final tag in DBService.instance.getFollowTagList()) {
              if (tag.userId.contains(oldFollowId)) {
                await DBService.instance.updateFollowTag(
                  tag.copyWith(
                    userId: tag.userId
                        .map((id) => id == oldFollowId ? newFollowId : id)
                        .toSet()
                        .toList(),
                  ),
                );
              }
            }
            await DBService.instance.deleteFollow(oldFollowId);
            if (!_isCurrentRoom(generation)) return;
            EventBus.instance.emit(Constant.kUpdateFollow, newFollowId);
          } else {
            followed.value = DBService.instance.getFollowExist(
              "${site.id}_$roomId",
            );
          }
        }
      }

      if (!_isCurrentRoom(generation)) return;
      getSuperChatMessage();
      followed.value = DBService.instance.getFollowExist("${site.id}_$roomId");
      addHistory();
      if (room.isRecord) addSysMsg("当前主播未开播，正在轮播录像");
    }
    if (reconnect &&
        (room.status || (!recovery && site.id != Constant.kDouyin))) {
      addSysMsg("开始连接弹幕服务器");
      initDanmau();
      unawaited(_startDanmaku(generation, room));
    }
  }

  Future<int> getQualityLevel() async {
    var qualityLevel = AppSettingsController.instance.qualityLevel.value;
    try {
      var connectivityResult = await (Connectivity().checkConnectivity());
      if (connectivityResult.contains(ConnectivityResult.mobile) &&
          !connectivityResult.contains(ConnectivityResult.wifi) &&
          !connectivityResult.contains(ConnectivityResult.ethernet)) {
        qualityLevel =
            AppSettingsController.instance.qualityLevelCellular.value;
      }
    } catch (e) {
      Log.logPrint(e);
    }
    return qualityLevel;
  }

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
        addSysMsg('弹幕暂时不可用，请刷新直播间重试');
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
    final media = Media(
      source.url(
        forceHttps: AppSettingsController.instance.playerForceHttps.value,
      ),
      httpHeaders: source.headers,
    );
    await runPlayerCommand(() async {
      if (!_playback.current(rev)) return;
      await initializePlayer();
      if (!_playback.current(rev)) return;
      _playback.opening();
      final play = !_shouldPause;
      _pausedByController = false;
      await playbackDiagnostics.measure(
        PlaybackStage.open,
        () => player.open(media, play: play),
      );
      if (_playback.current(rev)) {
        _pausedByController = !play;
        _playback.playing(
          play && (player.state.playing || player.state.buffering),
        );
        unawaited(_resolveLiveDuration());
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
    autoExitTimer?.cancel();
    autoExitTimer = null;
    if (!playerClosing) _playback.invalidate();
    _stopLiveDuration();
    return super.closePlayer();
  }

  /// 读取SC
  void getSuperChatMessage() async {
    final generation = _roomGeneration;
    try {
      var sc = await site.liveSite.getSuperChatMessage(
        roomId: detail.value!.roomId,
      );
      if (!_isCurrentRoom(generation)) return;
      for (final message in sc) {
        _queueSuperChat(message);
      }
    } catch (e) {
      if (!_isCurrentRoom(generation)) return;
      Log.logPrint(e);
      addSysMsg("SC读取失败");
    }
  }

  /// 移除掉已到期的SC
  void removeSuperChats() async {
    if (playerClosing || isBackground) return;
    var now = DateTime.now().millisecondsSinceEpoch;
    superChats.value = superChats
        .where((x) => x.endTime.millisecondsSinceEpoch > now)
        .toList();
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
  Future<void> followUser() async {
    if (detail.value == null) {
      return;
    }
    var id = "${site.id}_$roomId";
    await DBService.instance.addFollow(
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
  }

  /// 取消关注用户
  void removeFollowUser() async {
    if (detail.value == null) {
      return;
    }
    if (!await Utils.showAlertDialog("确定要取消关注该用户吗？", title: "取消关注")) {
      return;
    }

    var id = "${site.id}_$roomId";
    await DBService.instance.deleteFollow(id);
    followed.value = false;
    EventBus.instance.emit(Constant.kUpdateFollow, id);
  }

  void share() {
    if (detail.value == null) {
      return;
    }
    SharePlus.instance.share(ShareParams(uri: Uri.parse(detail.value!.url)));
  }

  void copyUrl() {
    if (detail.value == null) {
      return;
    }
    Utils.copyToClipboard(detail.value!.url);
    SmartDialog.showToast("已复制直播间链接");
  }

  /// 复制新生成的直播流
  void copyPlayUrl() async {
    // 未开播不复制
    if (!liveStatus.value) {
      return;
    }
    var playUrl = await site.liveSite.getPlayUrls(
      detail: detail.value!,
      quality: qualites[currentQuality],
    );
    if (playUrl.urls.isEmpty) {
      SmartDialog.showToast("无法读取播放地址");
      return;
    }
    Utils.copyToClipboard(playUrl.urls.first);
    SmartDialog.showToast("已复制播放直链");
  }

  /// 底部打开播放器设置
  void showDanmuSettingsSheet() {
    Utils.showBottomSheet(
      title: "弹幕设置",
      child: ListView(
        padding: AppStyle.edgeInsetsA12,
        children: [
          DanmuSettingsView(
            danmakuController: danmakuController,
            onTapDanmuShield: () {
              Get.back();
              showDanmuShield();
            },
          ),
        ],
      ),
    );
  }

  void showVolumeSlider(BuildContext targetContext) {
    SmartDialog.showAttach(
      targetContext: targetContext,
      alignment: Alignment.topCenter,
      displayTime: const Duration(seconds: 3),
      maskColor: const Color(0x00000000),
      builder: (context) {
        return Container(
          decoration: BoxDecoration(
            borderRadius: AppStyle.radius12,
            color: Theme.of(context).cardColor,
          ),
          padding: AppStyle.edgeInsetsA4,
          child: Obx(
            () => SizedBox(
              width: 200,
              child: Slider(
                min: 0,
                max: 100,
                value: AppSettingsController.instance.playerVolume.value,
                onChanged: (newValue) {
                  runPlayerCommand(
                    () => player.setVolume(newValue),
                  ).catchError((Object error) => Log.logPrint(error));
                  AppSettingsController.instance.setPlayerVolume(newValue);
                },
              ),
            ),
          ),
        );
      },
    );
  }

  PlaybackSource? get playbackSelection => _playback.source;

  // A recovery can replace or reorder the list while a picker is still open.
  void chooseQuality(PlaybackSource displayed, int index) {
    if (_selectionStillCurrent(displayed)) unawaited(getPlayUrl(index));
  }

  void chooseLine(PlaybackSource displayed, int index) {
    if (_selectionStillCurrent(displayed)) changePlayLine(index);
  }

  bool _selectionStillCurrent(PlaybackSource displayed) {
    if (playerClosing) return false;
    if (identical(displayed, playbackSelection)) return true;
    SmartDialog.showToast('播放源已更新，请重新选择');
    return false;
  }

  void showQualitySheet() {
    final selection = playbackSelection;
    if (selection == null) return;
    Utils.showBottomSheet(
      title: "切换清晰度",
      child: RadioGroup<int>(
        groupValue: selection.qualityIndex,
        onChanged: (index) {
          Get.back();
          if (index != null) chooseQuality(selection, index);
        },
        child: ListView.builder(
          itemCount: selection.qualities.length,
          itemBuilder: (_, i) => RadioListTile(
            value: i,
            title: Text(selection.qualities[i].quality),
          ),
        ),
      ),
    );
  }

  void showPlayUrlsSheet() {
    final selection = playbackSelection;
    if (selection == null) return;
    Utils.showBottomSheet(
      title: "切换线路",
      child: RadioGroup<int>(
        groupValue: selection.line,
        onChanged: (index) {
          Get.back();
          if (index != null) chooseLine(selection, index);
        },
        child: ListView.builder(
          itemCount: selection.urls.length,
          itemBuilder: (_, i) => RadioListTile(
            value: i,
            title: Text(PlaybackSource.lineLabel(i, selection.urls[i])),
          ),
        ),
      ),
    );
  }

  void showPlayerSettingsSheet() {
    Utils.showBottomSheet(
      title: "画面尺寸",
      child: Obx(
        () => RadioGroup(
          groupValue: AppSettingsController.instance.scaleMode.value,
          onChanged: (e) {
            AppSettingsController.instance.setScaleMode(e ?? 0);
            updateScaleMode();
          },
          child: ListView(
            padding: AppStyle.edgeInsetsV12,
            children: const [
              RadioListTile(
                value: 0,
                title: Text("适应"),
                visualDensity: VisualDensity.compact,
              ),
              RadioListTile(
                value: 1,
                title: Text("拉伸"),
                visualDensity: VisualDensity.compact,
              ),
              RadioListTile(
                value: 2,
                title: Text("铺满"),
                visualDensity: VisualDensity.compact,
              ),
              RadioListTile(
                value: 3,
                title: Text("16:9"),
                visualDensity: VisualDensity.compact,
              ),
              RadioListTile(
                value: 4,
                title: Text("4:3"),
                visualDensity: VisualDensity.compact,
              ),
            ],
          ),
        ),
      ),
    );
  }

  void showDanmuShield() {
    TextEditingController keywordController = TextEditingController();

    void addKeyword() async {
      if (keywordController.text.isEmpty) {
        SmartDialog.showToast("请输入关键词");
        return;
      }

      final rule = keywordController.text.trim();
      if (await AppSettingsController.instance.addValidatedShieldRule(rule) &&
          keywordController.text.trim() == rule) {
        keywordController.text = "";
      }
    }

    Utils.showBottomSheet(
      title: "关键词屏蔽",
      child: ListView(
        padding: AppStyle.edgeInsetsA12,
        children: [
          TextField(
            controller: keywordController,
            decoration: InputDecoration(
              contentPadding: AppStyle.edgeInsetsH12,
              border: const OutlineInputBorder(),
              hintText: "请输入关键词",
              suffixIcon: TextButton.icon(
                onPressed: addKeyword,
                icon: const Icon(Icons.add),
                label: const Text("添加"),
              ),
            ),
            onSubmitted: (e) {
              addKeyword();
            },
          ),
          AppStyle.vGap12,
          Obx(
            () => Text(
              "已添加${AppSettingsController.instance.shieldList.length}个关键词（点击移除）",
              style: Get.textTheme.titleSmall,
            ),
          ),
          AppStyle.vGap12,
          Obx(
            () => Wrap(
              runSpacing: 12,
              spacing: 12,
              children: AppSettingsController.instance.shieldList
                  .map(
                    (item) => InkWell(
                      borderRadius: AppStyle.radius24,
                      onTap: () {
                        AppSettingsController.instance.removeShieldList(item);
                      },
                      child: Container(
                        decoration: BoxDecoration(
                          border: Border.all(color: Colors.grey),
                          borderRadius: AppStyle.radius24,
                        ),
                        padding: AppStyle.edgeInsetsH12.copyWith(
                          top: 4,
                          bottom: 4,
                        ),
                        child: Text(item, style: Get.textTheme.bodyMedium),
                      ),
                    ),
                  )
                  .toList(),
            ),
          ),
        ],
      ),
    );
  }

  void showFollowUserSheet() {
    Utils.showBottomSheet(
      title: "关注列表",
      child: Obx(
        () => Stack(
          children: [
            RefreshIndicator(
              onRefresh: FollowService.instance.loadData,
              child: ListView.builder(
                itemCount: FollowService.instance.liveList.length,
                itemBuilder: (_, i) {
                  var item = FollowService.instance.liveList[i];
                  return Obx(
                    () => FollowUserItem(
                      item: item,
                      playing: rxSite.value.id == item.siteId &&
                          rxRoomId.value == item.roomId,
                      onTap: () {
                        Get.back();
                        resetRoom(Sites.allSites[item.siteId]!, item.roomId);
                      },
                    ),
                  );
                },
              ),
            ),
            if (Platform.isLinux || Platform.isWindows || Platform.isMacOS)
              Positioned(
                right: 12,
                bottom: 12,
                child: Obx(
                  () => DesktopRefreshButton(
                    refreshing: FollowService.instance.updating.value,
                    onPressed: FollowService.instance.loadData,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  void showAutoExitSheet() {
    if (AppSettingsController.instance.autoExitEnable.value &&
        !delayAutoExit.value) {
      SmartDialog.showToast("已设置了全局定时关闭");
      return;
    }
    Utils.showBottomSheet(
      title: "定时关闭",
      child: ListView(
        children: [
          Obx(
            () => SwitchListTile(
              title: Text("启用定时关闭", style: Get.textTheme.titleMedium),
              value: autoExitEnable.value,
              onChanged: (e) {
                autoExitEnable.value = e;

                setAutoExit();
                //controller.setAutoExitEnable(e);
              },
            ),
          ),
          Obx(
            () => ListTile(
              enabled: autoExitEnable.value,
              title: Text(
                "自动关闭时间：${autoExitMinutes.value ~/ 60}小时${autoExitMinutes.value % 60}分钟",
                style: Get.textTheme.titleMedium,
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () async {
                var value = await showTimePicker(
                  context: Get.context!,
                  initialTime: TimeOfDay(
                    hour: autoExitMinutes.value ~/ 60,
                    minute: autoExitMinutes.value % 60,
                  ),
                  initialEntryMode: TimePickerEntryMode.inputOnly,
                  builder: (_, child) {
                    return MediaQuery(
                      data: Get.mediaQuery.copyWith(
                        alwaysUse24HourFormat: true,
                      ),
                      child: child!,
                    );
                  },
                );
                if (value == null || (value.hour == 0 && value.minute == 0)) {
                  return;
                }
                var duration = Duration(
                  hours: value.hour,
                  minutes: value.minute,
                );
                autoExitMinutes.value = duration.inMinutes;
                AppSettingsController.instance.setRoomAutoExitDuration(
                  autoExitMinutes.value,
                );
                //setAutoExitDuration(duration.inMinutes);
                setAutoExit();
              },
            ),
          ),
        ],
      ),
    );
  }

  void openNaviteAPP() async {
    final current = detail.value;
    if (current == null) return;
    var naviteUrl = "";
    var webUrl = "";
    if (site.id == Constant.kBiliBili) {
      naviteUrl = "bilibili://live/${detail.value?.roomId}";
      webUrl = "https://live.bilibili.com/${detail.value?.roomId}";
    } else if (site.id == Constant.kDouyin) {
      final args = current.danmakuData;
      if (current.status && args is DouyinDanmakuArgs) {
        naviteUrl = "snssdk1128://webcast_room?room_id=${args.roomId}";
      }
      webUrl = "https://live.douyin.com/${current.roomId}";
    } else if (site.id == Constant.kHuya) {
      var args = detail.value?.danmakuData as HuyaDanmakuArgs;
      naviteUrl =
          "yykiwi://homepage/index.html?banneraction=https%3A%2F%2Fdiy-front.cdn.huya.com%2Fzt%2Ffrontpage%2Fcc%2Fupdate.html%3Fhyaction%3Dlive%26channelid%3D${args.subSid}%26subid%3D${args.subSid}%26liveuid%3D${args.subSid}%26screentype%3D1%26sourcetype%3D0%26fromapp%3Dhuya_wap%252Fclick%252Fopen_app_guide%26&fromapp=huya_wap/click/open_app_guide";
      webUrl = "https://www.huya.com/${detail.value?.roomId}";
    } else if (site.id == Constant.kDouyu) {
      naviteUrl =
          "douyulink://?type=90001&schemeUrl=douyuapp%3A%2F%2Froom%3FliveType%3D0%26rid%3D${detail.value?.roomId}";
      webUrl = "https://www.douyu.com/${detail.value?.roomId}";
    }
    try {
      if (naviteUrl.isNotEmpty &&
          await launchUrlString(naviteUrl, mode: LaunchMode.externalApplication)) {
        return;
      }
    } catch (e) {
      Log.logPrint(e);
    }
    if (webUrl.isNotEmpty &&
        !await launchUrlString(webUrl, mode: LaunchMode.externalApplication)) {
      SmartDialog.showToast("无法打开平台直播间");
    }
  }

  void resetRoom(Site site, String roomId) async {
    if (playerClosing || (this.site == site && this.roomId == roomId)) {
      return;
    }

    final generation = ++_roomGeneration;
    _playback.invalidate();
    detail.value = null;
    manuallyPaused.value = false;
    liveStatus.value = false;
    online.value = 0;
    _stopLiveDuration();
    liveDuration.value = '00:00:00';
    isVertical.value = site.id == Constant.kDouyin;
    rxSite.value = site;
    rxRoomId.value = roomId;

    // 清除全部消息
    _stopDanmaku();
    _invalidateMessageBatch(clearHistory: true);
    superChats.clear();
    danmakuController?.clear();

    // 重新设置LiveDanmaku
    liveDanmaku = site.liveSite.getDanmaku();

    // 停止播放
    try {
      await runPlayerCommand(() async {
        if (_isCurrentRoom(generation)) await _stopPlayback();
      });
    } catch (e) {
      Log.logPrint(e);
    }
    if (!_isCurrentRoom(generation)) return;
    // 刷新信息
    loadData();
  }

  void copyErrorDetail() {
    Utils.copyToClipboard('''直播平台：${rxSite.value.name}
房间号：${rxRoomId.value}
错误信息：
${error?.toString()}
----------------
$errorStack''');
    SmartDialog.showToast("已复制错误信息");
  }

  Future<void> _stopPlayback() async {
    // Exhausted recovery keeps its selection and the user's pause intent.
    if (_playback.source == null) manuallyPaused.value = false;
    _pausedByController = false;
    await player.stop();
  }

  bool get _shouldPause =>
      manuallyPaused.value ||
      (_playbackInBackground &&
          !pip.startingOrActive &&
          AppSettingsController.instance.playerAutoPause.value);

  /// Native PiP actions and in-app controls share one explicit user intent.
  /// A lifecycle transition may temporarily pause but must never override it.
  @override
  void requestPlayback(bool playing) {
    if (playerClosing || _playback.source == null) return;
    manuallyPaused.value = !playing;
    _reconcilePlayback(explicitResume: playing);
  }

  @override
  void onPictureInPictureChanged(bool active) {
    super.onPictureInPictureChanged(active);
    if (!playerClosing && _playbackInBackground) {
      _reconcilePlayback();
    }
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
    _reconcilePlayback();
  }

  void _reconcilePlayback({bool explicitResume = false}) {
    final generation = _roomGeneration;
    unawaited(
      runPlayerCommand(() async {
        if (!_isCurrentRoom(generation)) return;
        if (_shouldPause) {
          if (player.state.playing) {
            _playback.playing(false);
            await player.pause();
            _pausedByController = true;
          }
        } else if (_pausedByController || explicitResume) {
          _pausedByController = false;
          // play() seeks completed media back to zero. Recovery opens a fresh
          // source when the previous stream has already ended.
          if (!player.state.playing &&
              !player.state.completed &&
              !_playback.ended) {
            await player.play();
          }
        }
      }),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (playerClosing) {
      danmakuController?.setEnabled(false);
      return;
    }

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
      _chatBuffer.discardOverlay();
    } else {
      Log.d("返回前台");
      isBackground = false;
      danmakuForeground.value = true;
      danmakuController?.setEnabled(danmakuEnabled);
      _scheduleMessageFlush();
    }
  }

  void _stopLiveDuration() {
    _durationRequest?.cancel();
    _durationRequest = null;
    _liveDurationTimer?.cancel();
    _liveDurationTimer = null;
  }

  void startLiveDurationTimer() {
    _stopLiveDuration();
    final room = detail.value;
    if (room == null || !room.status) {
      liveDuration.value = "00:00:00";
      return;
    }
    _displayLiveDuration(room.showTime);
  }

  Future<void> _resolveLiveDuration() async {
    final room = detail.value;
    if (room == null ||
        !room.status ||
        room.showTime != null ||
        _durationRequest != null ||
        playerClosing) {
      return;
    }
    // Keep this token until refresh or a new broadcast. Switching CDN or
    // quality must not trigger another lookup for the same live session.
    final request = _durationRequest = RequestContext(
      timeout: const Duration(seconds: 3),
    );
    try {
      final time = await request.run(
        () => site.liveSite.resolveLiveStartTime(room),
      );
      if (!playerClosing && identical(_durationRequest, request)) {
        _displayLiveDuration(time);
      }
    } catch (_) {
      // The time is optional. Never replace a working stream with an error.
    }
  }

  void _displayLiveDuration(String? time) {
    final start = int.tryParse(time ?? '');
    if (start == null || start <= 0) {
      liveDuration.value = "--:--:--";
      return;
    }

    void updateDuration() {
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final duration = Duration(seconds: now > start ? now - start : 0);
      String pad(int value) => value.toString().padLeft(2, '0');
      liveDuration.value =
          '${pad(duration.inHours)}:${pad(duration.inMinutes % 60)}:${pad(duration.inSeconds % 60)}';
    }

    updateDuration();
    _liveDurationTimer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => updateDuration(),
    );
  }

  @override
  void onClose() {
    ++_roomGeneration;
    danmakuForeground.value = false;
    _invalidateMessageBatch(clearHistory: true);
    _danmakuVisibilityWorker?.dispose();
    _giftVisibilityWorker?.dispose();
    _filterRulesWorker?.dispose();
    if (_watchRegistered && Get.isRegistered<FollowService>()) {
      FollowService.instance.endWatching();
      _watchRegistered = false;
    }
    try {
      SmartDialog.dismiss(status: SmartStatus.loading);
      WidgetsBinding.instance.removeObserver(this);
      scrollController.removeListener(scrollListener);
      scrollController.dispose();
      _stopLiveDuration();
    } finally {
      super.onClose();
      danmakuController = null;
    }
  }
}
