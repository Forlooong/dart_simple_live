import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:path_provider/path_provider.dart';
import 'package:simple_live_core/simple_live_core.dart';
import 'package:workmanager/workmanager.dart';

import 'live_check_runner.dart';
import 'notification_store.dart';
import 'notification_subscription.dart';

bool get supportsLiveReminders =>
    defaultTargetPlatform == TargetPlatform.android ||
    defaultTargetPlatform == TargetPlatform.iOS;

// Must match the registered BGAppRefreshTask and the Info.plist allow-list.
const appleLiveCheckTask = 'com.xycz.simple-live.selected-rooms';
const liveCheckTask = 'simple_live.selected_rooms.check.v1';
const liveCheckUniqueName = 'simple_live.selected_rooms.periodic.v1';
const liveReminderSummaryPayload = 'simple_live.reminder_center.v1';
const liveNotificationChannel = AndroidNotificationChannel(
  'selected_room_live_v1',
  '关注直播间开播',
  description: '仅提醒你开启铃铛的直播间',
  importance: Importance.high,
);

const liveNotificationInitialization = InitializationSettings(
  android: AndroidInitializationSettings('ic_live_notification'),
  iOS: DarwinInitializationSettings(
    requestAlertPermission: false,
    requestBadgePermission: false,
    requestSoundPermission: false,
  ),
);

Future<bool> liveNotificationsAllowed(
  FlutterLocalNotificationsPlugin plugin, {
  bool request = false,
}) async {
  if (defaultTargetPlatform == TargetPlatform.iOS) {
    final apple = plugin
        .resolvePlatformSpecificImplementation<
          IOSFlutterLocalNotificationsPlugin
        >();
    if (request &&
        await apple?.requestPermissions(alert: true, sound: true) != true) {
      return false;
    }
    return (await apple?.checkPermissions())?.isEnabled == true;
  }
  final android = plugin
      .resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin
      >();
  if (request && await android?.requestNotificationsPermission() != true) {
    return false;
  }
  return await android?.areNotificationsEnabled() == true;
}

Future<FileNotificationStore> openNotificationStore() async {
  final support = await getApplicationSupportDirectory();
  return FileNotificationStore(Directory('${support.path}/live_notifications'));
}

// String.hashCode is not stable across app launches or Dart runtimes.
int liveNotificationId(String roomKey) {
  final bytes = sha256.convert(utf8.encode(roomKey)).bytes;
  return ((bytes[0] << 24) | (bytes[1] << 16) | (bytes[2] << 8) | bytes[3]) &
      0x7fffffff;
}

/// Workmanager invokes this in its own engine, including after process death.
@pragma('vm:entry-point')
void liveNotificationCallbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    final apple = Platform.isIOS;
    if ((!apple && !Platform.isAndroid) ||
        task != (apple ? appleLiveCheckTask : liveCheckTask)) {
      return true;
    }
    try {
      // No foreground services, player initialization or Hive access here.
      CoreLog.enableLog = false;
      final store = await openNotificationStore();
      final notifications = FlutterLocalNotificationsPlugin();
      await notifications.initialize(liveNotificationInitialization);
      final android = notifications
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      if (!await liveNotificationsAllowed(notifications)) return true;
      await android?.createNotificationChannel(liveNotificationChannel);
      final sites = <String, Future<LiveSite>>{};
      await LiveCheckRunner(
        store: store,
        // iOS refresh windows are short. The persisted cursor resumes next time.
        budget: apple
            ? const Duration(seconds: 20)
            : const Duration(minutes: 7),
        roomTimeout: Duration(seconds: apple ? 7 : 20),
        check: (room) async {
          final site = await sites.putIfAbsent(
            room.siteId,
            () async => switch (room.siteId) {
              'bilibili' =>
                BiliBiliSite()
                  ..cookie = await store.readPlatformCookie(room.siteId),
              'douyu' => DouyuSite(),
              'huya' => HuyaSite(),
              'douyin' =>
                DouyinSite()
                  ..cookie = await store.readPlatformCookie(room.siteId),
              _ => throw const FormatException('Unsupported site'),
            },
          );
          return site.getLiveStatus(roomId: room.roomId);
        },
        show: (room) => notifications.show(
          liveNotificationId(room.id),
          '${room.userName} 开播了',
          '点击进入直播间',
          const NotificationDetails(
            android: AndroidNotificationDetails(
              'selected_room_live_v1',
              '关注直播间开播',
              channelDescription: '仅提醒你开启铃铛的直播间',
              icon: 'ic_live_notification',
              importance: Importance.high,
              priority: Priority.high,
              // Reusing a stable ID replaces an older notification for this room.
              autoCancel: true,
              category: AndroidNotificationCategory.status,
            ),
            iOS: DarwinNotificationDetails(),
          ),
          payload: jsonEncode(room.toJson()),
        ),
        cancel: (room) => notifications.cancel(liveNotificationId(room.id)),
        showSummary: (count) => notifications.show(
          liveNotificationId(liveReminderSummaryPayload),
          '免打扰期间的开播提醒',
          '$count 个关注房间仍在直播',
          const NotificationDetails(
            android: AndroidNotificationDetails(
              'selected_room_live_v1',
              '关注直播间开播',
              icon: 'ic_live_notification',
              autoCancel: true,
            ),
            iOS: DarwinNotificationDetails(),
          ),
          payload: liveReminderSummaryPayload,
        ),
      ).run();
      return true;
    } catch (_) {
      // Temporary filesystem/plugin errors should retry with WorkManager backoff.
      // Do not log platform responses or account cookies from a headless engine.
      return false;
    }
  });
}

NotificationSubscription? notificationRoomFromPayload(String? payload) {
  if (payload == null) return null;
  try {
    final room = NotificationSubscription.fromJson(
      Map<String, dynamic>.from(jsonDecode(payload)),
    );
    if (!const {'bilibili', 'douyu', 'huya', 'douyin'}.contains(room.siteId) ||
        room.roomId.isEmpty ||
        room.id != '${room.siteId}_${room.roomId}') {
      return null;
    }
    return room;
  } catch (_) {
    return null;
  }
}
