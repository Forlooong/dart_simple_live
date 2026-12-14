import 'dart:async';
import 'dart:io';
import 'package:simple_live_core/simple_live_core.dart';

import 'package:canvas_danmaku/canvas_danmaku.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/material.dart';
import 'package:simple_live_tv_app/app/controller/base_controller.dart';
import 'package:get/get.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:simple_live_tv_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_tv_app/app/log.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

mixin PlayerMixin {
  final playbackDiagnostics = PlaybackDiagnostics();
  final _playerCommands = PlayerCommandQueue(
    onError: (error, stack) => Log.e('播放器命令失败：${error.runtimeType}', stack),
  );
  bool get playerClosing => _playerCommands.isClosing;
  Future<void> runPlayerCommand(Future<void> Function() command) =>
      _playerCommands.run(command);

  GlobalKey<VideoState> globalPlayerKey = GlobalKey<VideoState>();
  GlobalKey globalDanmuKey = GlobalKey();

  /// 播放器实例
  late final player = Player(
    configuration: const PlayerConfiguration(
      title: "Simple Live Player",
      // bufferSize:
      //     // media-kit #549
      //     AppSettingsController.instance.playerBufferSize.value * 1024 * 1024,
    ),
  );

  /// 初始化播放器并设置 ao 参数
  Future<void> initializePlayer() async {
    if (playerClosing) return;
    final pp = player.platform;
    if (pp is! NativePlayer) return;

    // Preserve the existing TV Android seekability workaround until live
    // FLV/HLS and record playback have been verified on TV hardware.
    if (Platform.isAndroid) {
      await pp.setProperty('force-seekable', 'yes');
    }
    if (playerClosing) return;
    // Use the same bounded in-memory cache as the phone player. A live stream
    // must not depend on a writable temporary directory on TV.
    await pp.setProperty('cache-on-disk', 'no');
  }

  late final videoController = VideoController(
    player,
    configuration: _videoConfiguration(),
  );

  VideoControllerConfiguration _videoConfiguration() {
    final settings = AppSettingsController.instance;
    final output = PlaybackOutput(Platform.operatingSystem).video(
      hardwareDecode: settings.hardwareDecode.value,
      compatibilityMode: settings.playerCompatMode.value,
    );
    return VideoControllerConfiguration(
      vo: output.vo,
      hwdec: output.hwdec,
      enableHardwareAcceleration: output.hardwareSurface,
      androidAttachSurfaceAfterVideoParameters: output.vo == 'mediacodec_embed',
    );
  }
}
mixin PlayerStateMixin on PlayerMixin {
  /// 是否显示弹幕
  RxBool showDanmakuState = false.obs;

  /// 是否显示控制器
  RxBool showControlsState = false.obs;

  /// 是否显示设置窗口
  RxBool showSettingState = false.obs;

  /// 是否显示弹幕设置窗口
  RxBool showDanmakuSettingState = false.obs;

  /// 是否处于锁定控制器状态
  RxBool lockControlsState = false.obs;

  /// 是否处于全屏状态
  RxBool fullScreenState = false.obs;

  /// 显示手势Tip
  RxBool showGestureTip = false.obs;

  /// 手势Tip文本
  RxString gestureTipText = "".obs;

  /// 显示提示底部Tip
  RxBool showBottomTip = false.obs;

  /// 提示底部Tip文本
  RxString bottomTipText = "".obs;

  /// 自动隐藏控制器计时器
  Timer? hideControlsTimer;

  /// 自动隐藏提示计时器
  Timer? hideSeekTipTimer;


  var showQualites = false.obs;
  var showLines = false.obs;

  /// 隐藏控制器
  void hideControls() {
    showControlsState.value = false;
    hideControlsTimer?.cancel();
  }

  void setLockState() {
    lockControlsState.value = !lockControlsState.value;
    if (lockControlsState.value) {
      showControlsState.value = false;
    } else {
      showControlsState.value = true;
    }
  }

  /// 显示控制器
  void showControls() {
    showControlsState.value = true;
    resetHideControlsTimer();
  }

  /// 开始隐藏控制器计时
  /// - 当点击控制器上时功能时需要重新计时
  void resetHideControlsTimer() {
    hideControlsTimer?.cancel();

    hideControlsTimer = Timer(
      const Duration(
        seconds: 5,
      ),
      hideControls,
    );
  }

  void updateScaleMode() {
    var boxFit = BoxFit.contain;
    double? aspectRatio;
    if (player.state.width != null && player.state.height != null) {
      aspectRatio = player.state.width! / player.state.height!;
    }

    if (AppSettingsController.instance.scaleMode.value == 0) {
      boxFit = BoxFit.contain;
    } else if (AppSettingsController.instance.scaleMode.value == 1) {
      boxFit = BoxFit.fill;
    } else if (AppSettingsController.instance.scaleMode.value == 2) {
      boxFit = BoxFit.cover;
    } else if (AppSettingsController.instance.scaleMode.value == 3) {
      boxFit = BoxFit.contain;
      aspectRatio = 16 / 9;
    } else if (AppSettingsController.instance.scaleMode.value == 4) {
      boxFit = BoxFit.contain;
      aspectRatio = 4 / 3;
    }
    globalPlayerKey.currentState?.update(
      aspectRatio: aspectRatio,
      fit: boxFit,
    );
  }
}
mixin PlayerDanmakuMixin on PlayerStateMixin {
  /// 弹幕控制器
  DanmakuController? danmakuController;

  void initDanmakuController(DanmakuController e) {
    danmakuController = e;
    // danmakuController?.updateOption(
    //   DanmakuOption(
    //     fontSize: AppSettingsController.instance.danmuSize.value.w,
    //     area: AppSettingsController.instance.danmuArea.value,
    //     duration: AppSettingsController.instance.danmuSpeed.value,
    //     opacity: AppSettingsController.instance.danmuOpacity.value,
    //     strokeWidth: AppSettingsController.instance.danmuStrokeWidth.value.w,
    //   ),
    // );
  }

  void updateDanmuOption(DanmakuOption? option) {
    if (danmakuController == null || option == null) return;
    danmakuController!.updateOption(option);
  }

  void disposeDanmakuController() {
    danmakuController?.clear();
  }

  void addDanmaku(List<DanmakuContentItem> items) {
    if (!showDanmakuState.value) {
      return;
    }
    for (var item in items) {
      danmakuController?.addDanmaku(item);
    }
  }
}
mixin PlayerSystemMixin on PlayerMixin, PlayerStateMixin, PlayerDanmakuMixin {
  final DeviceInfoPlugin deviceInfo = DeviceInfoPlugin();

  /// 初始化一些系统状态
  void initSystem() async {
    // 开始隐藏计时
    resetHideControlsTimer();
  }

  /// 释放一些系统状态
  Future resetSystem() async {
    await WakelockPlus.disable().catchError((Object _) {});
  }

  /// 是否是IOS16以下
  Future<bool> beforeIOS16() async {
    if (Platform.isIOS) {
      var info = await deviceInfo.iosInfo;
      var version = info.systemVersion;
      var versionInt = int.tryParse(version.split('.').first) ?? 0;
      return versionInt < 16;
    } else {
      return false;
    }
  }
}

class PlayerController extends BaseController
    with PlayerMixin, PlayerStateMixin, PlayerDanmakuMixin, PlayerSystemMixin {
  @override
  void onInit() {
    initSystem();
    initStream();
    super.onInit();
  }

  var width = 0.obs;
  var height = 0.obs;

  StreamSubscription<String>? _errorSubscription;
  StreamSubscription? _completedSubscription;
  StreamSubscription? _widthSubscription;
  StreamSubscription? _heightSubscription;
  StreamSubscription? _positionSubscription;
  StreamSubscription? _playingSubscription;
  StreamSubscription? _bufferingSubscription;

  void initStream() {
    _errorSubscription = player.stream.error.listen((event) {
      if (playerClosing) return;
      Log.d("播放器错误事件");
      if (event.contains('no sound.')) {
        return;
      }
      //SmartDialog.showToast(event);
      mediaError(event);
    });

    _completedSubscription = player.stream.completed.listen((event) {
      if (!playerClosing && event) {
        mediaEnd();
      }
    });
    _positionSubscription = player.stream.position.listen((position) {
      if (playerClosing) return;
      playbackDiagnostics.position(position);
      mediaPosition(position);
    });
    _playingSubscription = player.stream.playing.listen((value) {
      if (playerClosing) return;
      playbackDiagnostics.playing(value);
      mediaPlaying(value);
      unawaited(WakelockPlus.toggle(enable: value).catchError((Object _) {}));
    });
    _bufferingSubscription = player.stream.buffering.listen((value) {
      if (!playerClosing) playbackDiagnostics.buffering(value);
    });
    _widthSubscription = player.stream.width.listen((event) {
      if (playerClosing) return;
      Log.w(
          'width:$event  W:${(player.state.width)}  H:${(player.state.height)}');
      width.value = event ?? 0;
      // isVertical.value =
      //     (player.state.height ?? 9) > (player.state.width ?? 16);
    });
    _heightSubscription = player.stream.height.listen((event) {
      if (playerClosing) return;
      Log.w(
          'height:$event  W:${(player.state.width)}  H:${(player.state.height)}');
      height.value = event ?? 0;
      // isVertical.value =
      //     (player.state.height ?? 9) > (player.state.width ?? 16);
    });
  }

  Future<void> disposeStream() async {
    await Future.wait<void>([
      if (_errorSubscription != null) _errorSubscription!.cancel(),
      if (_completedSubscription != null) _completedSubscription!.cancel(),
      if (_widthSubscription != null) _widthSubscription!.cancel(),
      if (_heightSubscription != null) _heightSubscription!.cancel(),
      if (_positionSubscription != null) _positionSubscription!.cancel(),
      if (_playingSubscription != null) _playingSubscription!.cancel(),
      if (_bufferingSubscription != null) _bufferingSubscription!.cancel(),
    ]);
  }

  void mediaEnd() {}
  void mediaError(String error) {}
  void mediaPlaying(bool playing) {}

  void mediaPosition(Duration position) {}

  Future<void>? _closeFuture;
  static Future<void> _pendingCleanup = Future<void>.value();
  static Future<void> get pendingCleanup => _pendingCleanup;

  Future<void> closePlayer() {
    if (_closeFuture != null) return _closeFuture!;
    _playerCommands.stopAcceptingCommands();
    playbackDiagnostics.close();
    hideControlsTimer?.cancel();
    hideSeekTipTimer?.cancel();
    disposeDanmakuController();
    final streamsCanceled = disposeStream().catchError(
      (Object error, StackTrace stack) => Log.e('播放器订阅关闭失败', stack),
    );
    final closed = _closeFuture = _playerCommands.close(() async {
      await streamsCanceled;
      try {
        await player.dispose();
      } finally {
        await resetSystem();
      }
    });
    _pendingCleanup = Future.wait<void>([
      _pendingCleanup,
      closed.then<void>((_) {}, onError: (Object _, StackTrace __) {}),
    ]).then<void>((_) {});
    return closed;
  }

  @override
  void onClose() {
    unawaited(closePlayer());
    super.onClose();
  }
}
