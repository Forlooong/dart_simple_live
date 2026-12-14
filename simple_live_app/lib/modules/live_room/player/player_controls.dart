import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:canvas_danmaku/canvas_danmaku.dart';
import 'package:remixicon/remixicon.dart';
import 'package:simple_live_app/app/app_style.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/app/utils.dart';
import 'package:simple_live_app/modules/live_room/live_room_controller.dart';
import 'package:simple_live_app/modules/settings/danmu_settings_page.dart';
import 'package:simple_live_app/services/follow_service.dart';
import 'package:simple_live_app/widgets/desktop_refresh_button.dart';
import 'package:simple_live_app/widgets/follow_user_item.dart';
import 'package:window_manager/window_manager.dart';
import 'package:simple_live_app/widgets/superchat_card.dart';
import 'dart:async';
import 'package:simple_live_core/simple_live_core.dart';

Widget playerControls(VideoState videoState, LiveRoomController controller) {
  final controls = Obx(() {
    if (controller.fullScreenState.value) {
      return buildFullControls(videoState, controller);
    }
    return buildControls(videoState, controller);
  });
  if (Platform.isAndroid || Platform.isIOS) return controls;
  return Focus(
    canRequestFocus: false,
    onFocusChange: controller.setControlsFocused,
    child: CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (controller.smallWindowState.value) {
            controller.exitSmallWindow();
          } else if (controller.fullScreenState.value) {
            controller.exitFull();
          } else {
            Navigator.of(videoState.context).maybePop();
          }
        },
      },
      child: controls,
    ),
  );
}

/// One control for inline and full-screen playback. Keep resume reachable
/// when the controls auto-hide or iOS returns from a paused PiP session.
class PlaybackToggle extends StatelessWidget {
  const PlaybackToggle({super.key, required this.controller});

  final LiveRoomController controller;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: StreamBuilder<bool>(
        stream: controller.player.stream.buffering,
        initialData: controller.player.state.buffering,
        builder: (_, snapshot) => Obx(() {
          final paused = controller.manuallyPaused.value;
          if (!paused && snapshot.data == true) {
            return const IgnorePointer(child: CircularProgressIndicator());
          }
          if (controller.lockControlsState.value ||
              !controller.liveStatus.value ||
              controller.currentLineInfo.value.isEmpty ||
              (!paused && !controller.showControlsState.value)) {
            return const SizedBox.shrink();
          }
          return IconButton.filled(
            tooltip: paused ? '继续播放' : '暂停播放',
            style: IconButton.styleFrom(
              backgroundColor: Colors.black54,
              foregroundColor: Colors.white,
              minimumSize: const Size.square(48),
            ),
            icon: Icon(paused ? Icons.play_arrow_rounded : Icons.pause_rounded),
            iconSize: 32,
            onPressed: () => controller.requestPlayback(paused),
          );
        }),
      ),
    );
  }
}

enum _BarAction { quality, line, danmaku, volume, window, refresh }

/// Use the available video width, including split-screen and portrait streams.
/// Small windows keep every action reachable without shrinking tap targets.
class PlaybackToolbar extends StatelessWidget {
  const PlaybackToolbar({
    super.key,
    required this.controller,
    required this.fullScreen,
  });

  final LiveRoomController controller;
  final bool fullScreen;

  void _perform(_BarAction action, BuildContext anchor) {
    if (controller.playerClosing || !anchor.mounted) return;
    switch (action) {
      case _BarAction.quality:
        fullScreen
            ? showQualitesInfo(controller)
            : controller.showQualitySheet();
      case _BarAction.line:
        fullScreen ? showLinesInfo(controller) : controller.showPlayUrlsSheet();
      case _BarAction.danmaku:
        fullScreen
            ? showDanmakuSettings(controller)
            : controller.showDanmuSettingsSheet();
      case _BarAction.volume:
        controller.showVolumeSlider(anchor);
      case _BarAction.window:
        controller.enterSmallWindow();
      case _BarAction.refresh:
        controller.refreshRoom();
    }
  }

  Widget _sourceButton(BuildContext context, _BarAction action, String label) {
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 108),
      child: TextButton(
        onPressed: label.isEmpty ? null : () => _perform(action, context),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(color: Colors.white, fontSize: 15),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final desktop = switch (Theme.of(context).platform) {
      TargetPlatform.iOS || TargetPlatform.android => false,
      _ => true,
    };
    return LayoutBuilder(
      builder: (context, size) {
        final compact = size.maxWidth < (desktop ? 590 : 496);
        final tiny = size.maxWidth < 240;
        return IconTheme(
          data: const IconThemeData(color: Colors.white, size: 24),
          child: Row(
            children: [
              if (!tiny)
                IconButton(
                  tooltip: '重新加载直播',
                  onPressed: controller.refreshRoom,
                  icon: const Icon(Remix.refresh_line),
                ),
              Obx(() {
                final visible = controller.showDanmakuState.value;
                return IconButton(
                  tooltip: visible ? '关闭弹幕' : '开启弹幕',
                  onPressed: controller.showDanmakuState.toggle,
                  icon: ImageIcon(
                    AssetImage(
                      visible
                          ? 'assets/icons/icon_danmaku_close.png'
                          : 'assets/icons/icon_danmaku_open.png',
                    ),
                  ),
                );
              }),
              if (!compact)
                IconButton(
                  tooltip: '弹幕设置',
                  onPressed: () => _perform(_BarAction.danmaku, context),
                  icon: const ImageIcon(
                    AssetImage('assets/icons/icon_danmaku_setting.png'),
                  ),
                ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: FittedBox(
                    alignment: Alignment.centerLeft,
                    fit: BoxFit.scaleDown,
                    child: Obx(
                      () => Text(
                        controller.liveDuration.value,
                        style: const TextStyle(
                          fontSize: 14,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              if (compact)
                Builder(
                  builder: (anchor) => PopupMenuButton<_BarAction>(
                    tooltip: '更多播放选项',
                    icon: const Icon(Icons.more_vert, color: Colors.white),
                    onSelected: (action) => _perform(action, anchor),
                    itemBuilder: (_) => [
                      if (controller.currentQualityInfo.value.isNotEmpty)
                        PopupMenuItem(
                          value: _BarAction.quality,
                          child: Text(
                            '清晰度 · ${controller.currentQualityInfo.value}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      if (controller.currentLineInfo.value.isNotEmpty)
                        PopupMenuItem(
                          value: _BarAction.line,
                          child: Text(
                            '切换线路 · ${controller.currentLineInfo.value}',
                          ),
                        ),
                      const PopupMenuItem(
                        value: _BarAction.danmaku,
                        child: Text('弹幕设置'),
                      ),
                      if (tiny)
                        const PopupMenuItem(
                          value: _BarAction.refresh,
                          child: Text('重新加载直播'),
                        ),
                      if (desktop)
                        const PopupMenuItem(
                          value: _BarAction.volume,
                          child: Text('音量'),
                        ),
                      if (desktop && !fullScreen)
                        const PopupMenuItem(
                          value: _BarAction.window,
                          child: Text('小窗播放'),
                        ),
                    ],
                  ),
                )
              else ...[
                if (desktop)
                  Builder(
                    builder: (anchor) => IconButton(
                      tooltip: '音量',
                      onPressed: () => _perform(_BarAction.volume, anchor),
                      icon: const Icon(Icons.volume_down),
                    ),
                  ),
                Obx(
                  () => _sourceButton(
                    context,
                    _BarAction.quality,
                    controller.currentQualityInfo.value,
                  ),
                ),
                Obx(
                  () => _sourceButton(
                    context,
                    _BarAction.line,
                    controller.currentLineInfo.value,
                  ),
                ),
                if (desktop && !fullScreen)
                  IconButton(
                    tooltip: '小窗播放',
                    onPressed: controller.enterSmallWindow,
                    icon: const Icon(Icons.picture_in_picture),
                  ),
              ],
              IconButton(
                tooltip: fullScreen ? '退出全屏或小窗' : '全屏',
                onPressed: () {
                  if (!fullScreen) {
                    controller.enterFullScreen();
                  } else if (controller.smallWindowState.value) {
                    controller.exitSmallWindow();
                  } else {
                    controller.exitFull();
                  }
                },
                icon: Icon(
                  fullScreen
                      ? Remix.fullscreen_exit_fill
                      : Remix.fullscreen_line,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

Widget buildFullControls(VideoState videoState, LiveRoomController controller) {
  var padding = MediaQuery.of(videoState.context).padding;
  return DragToMoveArea(
    child: Stack(
      children: [
        Container(),
        buildDanmuView(videoState, controller),
        _buildGiftOverlay(controller),

        // 左下角SC显示
        Obx(
          () => Visibility(
            visible:
                AppSettingsController.instance.playershowSuperChat.value &&
                ((!Platform.isAndroid && !Platform.isIOS) ||
                    controller.fullScreenState.value),
            child: Positioned(
              left: 24,
              bottom: 24,
              child: PlayerSuperChatOverlay(controller: controller),
            ),
          ),
        ),

        Positioned.fill(
          child: GestureDetector(
            onTap: controller.onTap,
            onDoubleTapDown: controller.onDoubleTap,
            onLongPress: () {
              if (controller.lockControlsState.value) {
                return;
              }
              showFollowUser(controller);
            },
            onVerticalDragStart: controller.onVerticalDragStart,
            onVerticalDragUpdate: controller.onVerticalDragUpdate,
            onVerticalDragEnd: controller.onVerticalDragEnd,
            child: MouseRegion(
              onHover: (PointerHoverEvent event) {
                controller.onHover(event, videoState.context);
              },
              child: Container(
                width: double.infinity,
                height: double.infinity,
                color: Colors.transparent,
                // child: Visibility(
                //   //拖拽区域
                //   visible: controller.smallWindowState.value,
                //   child: DragToMoveArea(
                //       child: Container(
                //     width: double.infinity,
                //     height: double.infinity,
                //     color: Colors.transparent,
                //   )),
                // ),
              ),
            ),
          ),
        ),

        PlaybackToggle(controller: controller),

        // 顶部
        Obx(
          () => AnimatedPositioned(
            left: 0,
            right: 0,
            top:
                (controller.showControlsState.value &&
                    !controller.lockControlsState.value)
                ? 0
                : -(48 + padding.top),
            duration: const Duration(milliseconds: 200),
            child: Container(
              height: 48 + padding.top,
              padding: EdgeInsets.only(
                left: padding.left + 12,
                right: padding.right + 12,
                top: padding.top,
              ),
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.bottomCenter,
                  end: Alignment.topCenter,
                  colors: [Colors.transparent, Colors.black87],
                ),
              ),
              child: Row(
                children: [
                  IconButton(
                    tooltip: '退出全屏或小窗',
                    onPressed: () {
                      if (controller.smallWindowState.value) {
                        controller.exitSmallWindow();
                      } else {
                        controller.exitFull();
                      }
                    },
                    icon: const Icon(
                      Icons.arrow_back,
                      color: Colors.white,
                      size: 24,
                    ),
                  ),
                  AppStyle.hGap12,
                  Expanded(
                    child: Text(
                      "${controller.detail.value?.title} - ${controller.detail.value?.userName}",
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white, fontSize: 16),
                    ),
                  ),
                  AppStyle.hGap12,
                  IconButton(
                    tooltip: '截取直播画面',
                    onPressed: () {
                      controller.saveScreenshot();
                    },
                    icon: const Icon(
                      Icons.camera_alt_outlined,
                      color: Colors.white,
                      size: 24,
                    ),
                  ),
                  IconButton(
                    tooltip: '打开关注列表',
                    onPressed: () {
                      showFollowUser(controller);
                    },
                    icon: const Icon(
                      Remix.play_list_2_line,
                      color: Colors.white,
                      size: 24,
                    ),
                  ),
                  ValueListenableBuilder<bool>(
                    valueListenable: controller.pip.available,
                    builder: (_, available, child) =>
                        available ? child! : const SizedBox.shrink(),
                    child: IconButton(
                      tooltip: '进入画中画',
                      onPressed: () {
                        controller.enablePIP();
                      },
                      icon: const Icon(
                        Icons.picture_in_picture,
                        color: Colors.white,
                        size: 24,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '播放器设置',
                    onPressed: () {
                      showPlayerSettings(controller);
                    },
                    icon: const Icon(
                      Icons.more_horiz,
                      color: Colors.white,
                      size: 24,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        // 底部
        Obx(
          () => AnimatedPositioned(
            left: 0,
            right: 0,
            bottom:
                (controller.showControlsState.value &&
                    !controller.lockControlsState.value)
                ? 0
                : -(80 + padding.bottom),
            duration: const Duration(milliseconds: 200),
            child: Container(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Colors.transparent, Colors.black87],
                ),
              ),
              padding: EdgeInsets.only(
                left: padding.left + 12,
                right: padding.right + 12,
                bottom: padding.bottom,
              ),
              child: PlaybackToolbar(controller: controller, fullScreen: true),
            ),
          ),
        ),

        // 右侧锁定
        Obx(
          () => AnimatedPositioned(
            top: 0,
            bottom: 0,
            right: controller.showControlsState.value
                ? padding.right + 12
                : -(64 + padding.right),
            duration: const Duration(milliseconds: 200),
            child: buildLockButton(controller),
          ),
        ),
        // 左侧锁定
        Obx(
          () => AnimatedPositioned(
            top: 0,
            bottom: 0,
            left: controller.showControlsState.value
                ? padding.left + 12
                : -(64 + padding.right),
            duration: const Duration(milliseconds: 200),
            child: buildLockButton(controller),
          ),
        ),
        Obx(
          () => Offstage(
            offstage: !controller.showGestureTip.value,
            child: Center(
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.grey.shade900,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  controller.gestureTipText.value,
                  style: const TextStyle(fontSize: 18, color: Colors.white),
                ),
              ),
            ),
          ),
        ),
      ],
    ),
  );
}

Widget buildLockButton(LiveRoomController controller) {
  return Center(
    child: InkWell(
      onTap: () {
        controller.setLockState();
      },
      child: Container(
        decoration: BoxDecoration(
          color: Colors.black45,
          borderRadius: AppStyle.radius8,
        ),
        width: 40,
        height: 40,
        child: Center(
          child: Icon(
            controller.lockControlsState.value
                ? Icons.lock_outline_rounded
                : Icons.lock_open_outlined,
            color: Colors.white,
            size: 20,
          ),
        ),
      ),
    ),
  );
}

Widget buildControls(VideoState videoState, LiveRoomController controller) {
  return Stack(
    children: [
      Container(),
      buildDanmuView(videoState, controller),
      _buildGiftOverlay(controller),

      // 左下角SC显示
      Obx(
        () => Visibility(
          visible:
              AppSettingsController.instance.playershowSuperChat.value &&
              ((!Platform.isAndroid && !Platform.isIOS) ||
                  controller.fullScreenState.value),
          child: Positioned(
            left: 24,
            bottom: 24,
            child: PlayerSuperChatOverlay(controller: controller),
          ),
        ),
      ),

      Positioned.fill(
        child: GestureDetector(
          onTap: controller.onTap,
          onDoubleTapDown: controller.onDoubleTap,
          onVerticalDragStart: controller.onVerticalDragStart,
          onVerticalDragUpdate: controller.onVerticalDragUpdate,
          onVerticalDragEnd: controller.onVerticalDragEnd,
          //onLongPress: controller.showDebugInfo,
          child: MouseRegion(
            onEnter: controller.onEnter,
            child: Container(
              width: double.infinity,
              height: double.infinity,
              color: Colors.transparent,
            ),
          ),
        ),
      ),
      PlaybackToggle(controller: controller),
      Obx(
        () => AnimatedPositioned(
          left: 0,
          right: 0,
          bottom: controller.showControlsState.value ? 0 : -48,
          duration: const Duration(milliseconds: 200),
          child: Container(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Colors.transparent, Colors.black87],
              ),
            ),
            child: PlaybackToolbar(controller: controller, fullScreen: false),
          ),
        ),
      ),
      Obx(
        () => Offstage(
          offstage: !controller.showGestureTip.value,
          child: Center(
            child: Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.grey.shade900,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                controller.gestureTipText.value,
                style: const TextStyle(fontSize: 18, color: Colors.white),
              ),
            ),
          ),
        ),
      ),
    ],
  );
}

Widget _buildGiftOverlay(LiveRoomController controller) => Positioned(
  top: 12,
  right: 12,
  child: IgnorePointer(
    child: Obx(() {
      final gift = controller.giftOverlay.value;
      if (gift == null || controller.showControlsState.value ||
          !AppSettingsController.instance.showGifts.value) {
        return const SizedBox.shrink();
      }
      return Container(
        constraints: const BoxConstraints(maxWidth: 230),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: Colors.black87,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(gift.description, maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(color: Colors.white)),
      );
    }),
  ),
);

Widget buildDanmuView(VideoState videoState, LiveRoomController controller) {
  var padding = MediaQuery.of(videoState.context).padding;
  return Positioned.fill(
    top: padding.top,
    bottom: padding.bottom,
    child: Obx(
      () => Offstage(
        offstage: !controller.danmakuEnabled,
        child: Padding(
          padding: controller.fullScreenState.value
              ? EdgeInsets.only(
                  top: AppSettingsController.instance.danmuTopMargin.value,
                  bottom:
                      AppSettingsController.instance.danmuBottomMargin.value,
                )
              : EdgeInsets.zero,
          child: DanmakuScreen(
            key: controller.globalDanmuKey,
            enabled: controller.danmakuEnabled,
            createdController: controller.initDanmakuController,
            option: DanmakuOption(
              fontSize: AppSettingsController.instance.danmuSize.value,
              area: AppSettingsController.instance.danmuArea.value,
              duration: AppSettingsController.instance.danmuSpeed.value.toInt(),
              opacity: AppSettingsController.instance.danmuOpacity.value,
              //strokeWidth: AppSettingsController.instance.danmuStrokeWidth.value,
              fontWeight: AppSettingsController.instance.danmuFontWeight.value,
            ),
          ),
        ),
      ),
    ),
  );
}

void showLinesInfo(LiveRoomController controller) {
  if (controller.isVertical.value) {
    controller.showPlayUrlsSheet();
    return;
  }
  final selection = controller.playbackSelection;
  if (selection == null) return;
  Utils.showRightDialog(
    title: "线路",
    useSystem: true,
    child: ListView.builder(
      padding: EdgeInsets.zero,
      itemCount: selection.urls.length,
      itemBuilder: (_, i) => ListTile(
        selected: selection.line == i,
        title: Text(
          PlaybackSource.lineLabel(i, selection.urls[i]),
          style: const TextStyle(fontSize: 14),
        ),
        minLeadingWidth: 16,
        onTap: () {
          Utils.hideRightDialog();
          controller.chooseLine(selection, i);
        },
      ),
    ),
  );
}

void showQualitesInfo(LiveRoomController controller) {
  if (controller.isVertical.value) {
    controller.showQualitySheet();
    return;
  }
  final selection = controller.playbackSelection;
  if (selection == null) return;
  Utils.showRightDialog(
    title: "清晰度",
    useSystem: true,
    child: ListView.builder(
      padding: EdgeInsets.zero,
      itemCount: selection.qualities.length,
      itemBuilder: (_, i) {
        var item = selection.qualities[i];
        return ListTile(
          selected: selection.qualityIndex == i,
          title: Text(item.quality, style: const TextStyle(fontSize: 14)),
          minLeadingWidth: 16,
          onTap: () {
            Utils.hideRightDialog();
            controller.chooseQuality(selection, i);
          },
        );
      },
    ),
  );
}

void showDanmakuSettings(LiveRoomController controller) {
  if (controller.isVertical.value) {
    controller.showDanmuSettingsSheet();
    return;
  }
  Utils.showRightDialog(
    title: "弹幕设置",
    width: 400,
    useSystem: true,
    child: ListView(
      padding: AppStyle.edgeInsetsA12,
      children: [
        DanmuSettingsView(danmakuController: controller.danmakuController),
      ],
    ),
  );
}

void showPlayerSettings(LiveRoomController controller) {
  if (controller.isVertical.value) {
    controller.showPlayerSettingsSheet();
    return;
  }
  Utils.showRightDialog(
    title: "设置",
    width: 320,
    useSystem: true,
    child: Obx(
      () => RadioGroup(
        groupValue: AppSettingsController.instance.scaleMode.value,
        onChanged: (e) {
          AppSettingsController.instance.setScaleMode(e ?? 0);
          controller.updateScaleMode();
        },
        child: ListView(
          padding: AppStyle.edgeInsetsV12,
          children: [
            Padding(
              padding: AppStyle.edgeInsetsH16,
              child: Text("画面尺寸", style: Get.textTheme.titleMedium),
            ),
            const RadioListTile(
              value: 0,
              contentPadding: AppStyle.edgeInsetsH4,
              title: Text("适应"),
              visualDensity: VisualDensity.compact,
            ),
            const RadioListTile(
              value: 1,
              contentPadding: AppStyle.edgeInsetsH4,
              title: Text("拉伸"),
              visualDensity: VisualDensity.compact,
            ),
            const RadioListTile(
              value: 2,
              contentPadding: AppStyle.edgeInsetsH4,
              title: Text("铺满"),
              visualDensity: VisualDensity.compact,
            ),
            const RadioListTile(
              value: 3,
              contentPadding: AppStyle.edgeInsetsH4,
              title: Text("16:9"),
              visualDensity: VisualDensity.compact,
            ),
            const RadioListTile(
              value: 4,
              contentPadding: AppStyle.edgeInsetsH4,
              title: Text("4:3"),
              visualDensity: VisualDensity.compact,
            ),
          ],
        ),
      ),
    ),
  );
}

void showFollowUser(LiveRoomController controller) {
  if (controller.isVertical.value) {
    controller.showFollowUserSheet();
    return;
  }

  Utils.showRightDialog(
    title: "关注列表",
    width: 400,
    useSystem: true,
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
                    playing:
                        controller.rxSite.value.id == item.siteId &&
                        controller.rxRoomId.value == item.roomId,
                    onTap: () {
                      Utils.hideRightDialog();
                      controller.resetRoom(
                        Sites.allSites[item.siteId]!,
                        item.roomId,
                      );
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

class PlayerSuperChatCard extends StatefulWidget {
  final LiveSuperChatMessage message;
  final VoidCallback onExpire;
  final int duration;
  const PlayerSuperChatCard({
    required this.message,
    required this.onExpire,
    required this.duration,
    Key? key,
  }) : super(key: key);
  @override
  State<PlayerSuperChatCard> createState() => _PlayerSuperChatCardState();
}

class _PlayerSuperChatCardState extends State<PlayerSuperChatCard> {
  late Timer timer;
  late int countdown;
  @override
  void initState() {
    super.initState();
    countdown = widget.duration;
    timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (countdown <= 1) {
        widget.onExpire();
        timer.cancel();
        return;
      }
      setState(() {
        countdown -= 1;
      });
    });
  }

  @override
  void dispose() {
    timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: 0.65,
      child: SuperChatCard(
        widget.message,
        onExpire: () {},
        customCountdown: countdown,
      ),
    );
  }
}

class LocalDisplaySC {
  final LiveSuperChatMessage sc;
  final DateTime expireAt;
  final int duration;
  LocalDisplaySC(this.sc, this.expireAt, this.duration);
}

class PlayerSuperChatOverlay extends StatefulWidget {
  final LiveRoomController controller;
  const PlayerSuperChatOverlay({required this.controller, Key? key})
    : super(key: key);
  @override
  State<PlayerSuperChatOverlay> createState() => _PlayerSuperChatOverlayState();
}

class _PlayerSuperChatOverlayState extends State<PlayerSuperChatOverlay> {
  final List<LocalDisplaySC> _displayed = [];
  final Map<LocalDisplaySC, Timer> _timers = {};
  late Worker _worker;

  void _addSC(LiveSuperChatMessage sc, {int? customSeconds}) {
    if (_displayed.any((e) => e.sc == sc)) return;
    int showSeconds = customSeconds ?? 15;
    final expireAt = DateTime.now().add(Duration(seconds: showSeconds));
    final localSC = LocalDisplaySC(sc, expireAt, showSeconds);
    _displayed.add(localSC);
    _timers[localSC] = Timer(Duration(seconds: showSeconds), () {
      setState(() {
        _displayed.remove(localSC);
        _timers.remove(localSC)?.cancel();
      });
    });
    setState(() {});
  }

  @override
  void initState() {
    super.initState();
    // 首次进房时同步已有SC
    final now = DateTime.now().millisecondsSinceEpoch;
    for (var sc in widget.controller.superChats) {
      int remain = (sc.endTime.millisecondsSinceEpoch - now) ~/ 1000;
      if (remain > 0) {
        _addSC(sc, customSeconds: remain < 15 ? remain : 15);
      }
    }
    // 监听SC列表变化
    _worker = ever<List<LiveSuperChatMessage>>(widget.controller.superChats, (
      list,
    ) {
      // 新增
      for (var sc in list) {
        if (!_displayed.any((e) => e.sc == sc)) {
          _addSC(sc);
        }
      }
      // 移除
      _displayed.removeWhere((e) => !list.contains(e.sc));
      setState(() {});
    });
  }

  @override
  void dispose() {
    _worker.dispose();
    for (var t in _timers.values) {
      t.cancel();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final sorted = _displayed.toList()
      ..sort((a, b) => a.sc.endTime.compareTo(b.sc.endTime));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var localSC in sorted)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: SizedBox(
              width: 240,
              child: PlayerSuperChatCard(
                message: localSC.sc,
                onExpire: () {},
                duration: localSC.duration,
              ),
            ),
          ),
      ],
    );
  }
}
