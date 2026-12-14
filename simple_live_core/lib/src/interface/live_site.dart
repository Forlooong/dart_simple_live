import 'package:simple_live_core/src/model/live_anchor_item.dart';
import '../common/status_refresh.dart';
import '../model/live_room_status.dart';

import '../interface/live_danmaku.dart';
import '../model/live_category_result.dart';
import '../model/live_message.dart';
import '../model/live_play_url.dart';
import '../model/live_room_detail.dart';
import '../model/live_search_result.dart';

import '../model/live_category.dart';
import '../model/live_play_quality.dart';
import '../model/live_room_item.dart';

class LiveSite {
  final _statusCache = LiveRoomStatusCache();
  int _statusConfigurationVersion = 0;
  int get statusConfigurationVersion => _statusConfigurationVersion;

  LiveRoomStatus? peekRoomStatus(String roomId) =>
      _statusCache.peek(roomId, _statusConfigurationVersion);

  /// Call when credentials or other status-query configuration changes.
  void invalidateStatusCache() {
    _statusConfigurationVersion++;
    _statusCache.clear();
  }

  Future<LiveRoomStatus> getRoomStatusCached({
    required String roomId,
    bool automatic = false,
  }) => _statusCache.get(
    roomId,
    statusConfigurationVersion,
    () => getRoomStatusSnapshot(roomId: roomId),
    automatic: automatic,
  );

  Future<LiveRoomStatus> getRoomStatusSnapshot({
    required String roomId,
  }) async => LiveRoomStatus(live: await getLiveStatus(roomId: roomId));

  /// 站点唯一ID
  String id = "";

  /// 站点名称
  String name = "";

  /// 站点名称
  LiveDanmaku getDanmaku() => LiveDanmaku();

  /// 读取网站的分类
  Future<List<LiveCategory>> getCategores() {
    return Future.value(<LiveCategory>[]);
  }

  /// 搜索直播间
  Future<LiveSearchRoomResult> searchRooms(String keyword, {int page = 1}) {
    return Future.value(
      LiveSearchRoomResult(hasMore: false, items: <LiveRoomItem>[]),
    );
  }

  /// 搜索直播间
  Future<LiveSearchAnchorResult> searchAnchors(String keyword, {int page = 1}) {
    return Future.value(
      LiveSearchAnchorResult(hasMore: false, items: <LiveAnchorItem>[]),
    );
  }

  /// 读取类目下房间
  Future<LiveCategoryResult> getCategoryRooms(
    LiveSubCategory category, {
    int page = 1,
  }) {
    return Future.value(
      LiveCategoryResult(hasMore: false, items: <LiveRoomItem>[]),
    );
  }

  /// 读取推荐的房间
  Future<LiveCategoryResult> getRecommendRooms({int page = 1}) {
    return Future.value(
      LiveCategoryResult(hasMore: false, items: <LiveRoomItem>[]),
    );
  }

  /// 读取房间详情
  Future<LiveRoomDetail> getRoomDetail({required String roomId}) {
    return Future.value(
      LiveRoomDetail(
        cover: '',
        online: 0,
        roomId: '',
        status: false,
        title: '',
        url: '',
        userAvatar: '',
        userName: '',
      ),
    );
  }

  /// Video refresh must not wait for a separate chat endpoint.
  Future<LiveRoomDetail> getPlaybackDetail({required String roomId}) =>
      getRoomDetail(roomId: roomId);

  /// Optional metadata for clients that display elapsed live time. Resolve it
  /// after opening the video so this endpoint cannot delay playback.
  Future<String?> resolveLiveStartTime(LiveRoomDetail detail) async =>
      detail.showTime;

  /// Called when connecting chat, independently of video and its retries.
  Future<dynamic> getDanmakuArgs(LiveRoomDetail detail) async =>
      detail.danmakuData;

  /// 读取房间清晰度
  Future<List<LivePlayQuality>> getPlayQualites({
    required LiveRoomDetail detail,
  }) {
    return Future.value(<LivePlayQuality>[]);
  }

  /// 读取播放链接
  Future<LivePlayUrl> getPlayUrls({
    required LiveRoomDetail detail,
    required LivePlayQuality quality,
  }) {
    return Future.value(LivePlayUrl(urls: []));
  }

  /// 查询直播状态
  Future<bool> getLiveStatus({required String roomId}) {
    return Future.value(false);
  }

  /// 读取指定房间的SC
  Future<List<LiveSuperChatMessage>> getSuperChatMessage({
    required String roomId,
  }) {
    return Future.value([]);
  }
}
