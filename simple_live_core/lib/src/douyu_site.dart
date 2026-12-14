import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:simple_live_core/src/common/core_error.dart';
import 'package:simple_live_core/src/common/http_client.dart';
import 'package:simple_live_core/src/common/request_context.dart';
import 'package:simple_live_core/src/common/playback_response.dart';
import 'package:simple_live_core/src/common/live_status_parser.dart';
import 'package:simple_live_core/src/danmaku/douyu_danmaku.dart';
import 'package:simple_live_core/src/interface/live_danmaku.dart';
import 'package:simple_live_core/src/interface/live_site.dart';
import 'package:simple_live_core/src/model/live_anchor_item.dart';
import 'package:simple_live_core/src/model/live_category.dart';
import 'package:simple_live_core/src/model/live_message.dart';
import 'package:simple_live_core/src/model/live_play_url.dart';
import 'package:simple_live_core/src/model/live_room_item.dart';
import 'package:simple_live_core/src/model/live_search_result.dart';
import 'package:simple_live_core/src/model/live_room_detail.dart';
import 'package:simple_live_core/src/model/live_play_quality.dart';
import 'package:simple_live_core/src/model/live_category_result.dart';
import 'package:simple_live_core/src/model/live_room_status.dart';
import 'package:html_unescape/html_unescape.dart';
import 'package:simple_live_core/src/scripts/douyu_sign.dart';

class DouyuSite extends LiveSite {
  @override
  String id = "douyu";

  @override
  String name = "斗鱼直播";

  @override
  LiveDanmaku getDanmaku() => DouyuDanmaku();

  @override
  Future<List<LiveCategory>> getCategores() async {
    List<LiveCategory> categories = [];
    var result = await HttpClient.instance.getJson(
      "https://m.douyu.com/api/cate/list",
    );
    var subCateList = result["data"]["cate2Info"] as List;
    for (var item in result["data"]["cate1Info"]) {
      var cate1Id = item["cate1Id"];
      var cate1Name = item["cate1Name"];
      List<LiveSubCategory> subCategories = [];
      subCateList.where((x) => x["cate1Id"] == cate1Id).forEach((element) {
        subCategories.add(
          LiveSubCategory(
            pic: element["icon"],
            id: element["cate2Id"].toString(),
            parentId: cate1Id.toString(),
            name: element["cate2Name"].toString(),
          ),
        );
      });
      categories.add(
        LiveCategory(
          id: cate1Id.toString(),
          name: cate1Name.toString(),
          children: subCategories,
        ),
      );
    }
    // 根据ID排序
    categories.sort((a, b) => int.parse(a.id).compareTo(int.parse(b.id)));

    return categories;
  }

  @override
  Future<LiveCategoryResult> getCategoryRooms(
    LiveSubCategory category, {
    int page = 1,
  }) async {
    var result = await HttpClient.instance.getJson(
      "https://www.douyu.com/gapi/rkc/directory/mixList/2_${category.id}/$page",
      queryParameters: {},
    );

    var items = <LiveRoomItem>[];
    for (var item in result['data']['rl']) {
      if (item["type"] != 1) {
        continue;
      }
      var roomItem = LiveRoomItem(
        cover: item['rs16'].toString(),
        online: item['ol'],
        roomId: item['rid'].toString(),
        title: item['rn'].toString(),
        userName: item['nn'].toString(),
      );
      items.add(roomItem);
    }
    var hasMore = page < result['data']['pgcnt'];
    return LiveCategoryResult(hasMore: hasMore, items: items);
  }

  @override
  Future<List<LivePlayQuality>> getPlayQualites({
    required LiveRoomDetail detail,
  }) async {
    var data = detail.data.toString();
    data += "&cdn=&rate=-1&ver=Douyu_223061205&iar=1&ive=1&hevc=0&fa=0";
    List<LivePlayQuality> qualities = [];
    var result = await HttpClient.instance.postJson(
      "https://www.douyu.com/lapi/live/getH5Play/${detail.roomId}",
      data: data,
      formUrlEncoded: true,
    );

    final response = playbackData(result, id, codeKey: 'error');
    final cdnList = playbackList(response['cdnsWithName'], id);
    final primary = <String>{};
    final fallback = <String>{};
    for (final item in cdnList.whereType<Map>()) {
      final cdn = item['cdn'];
      if (cdn is! String || cdn.trim().isEmpty) continue;
      (cdn.startsWith('scdn') ? fallback : primary).add(cdn);
    }
    final cdns = [...primary, ...fallback];
    final rates = playbackList(response['multirates'], id);
    final seen = <int>{};
    for (final item in rates.whereType<Map>()) {
      final rate = item['rate'];
      if (rate is! int || item['name'] is! String || !seen.add(rate)) continue;
      qualities.add(
        LivePlayQuality(
          id: item['rate'].toString(),
          quality: item["name"].toString(),
          data: DouyuPlayData(item["rate"], cdns),
        ),
      );
    }
    if ((cdnList.isNotEmpty && cdns.isEmpty) ||
        (rates.isNotEmpty && qualities.isEmpty)) {
      invalidPlayback(id);
    }
    if (cdns.isEmpty || qualities.isEmpty) {
      throw CoreError(
        '没有可用播放线路',
        kind: CoreErrorKind.noPlayableSource,
        site: id,
      );
    }
    return qualities;
  }

  @override
  Future<LivePlayUrl> getPlayUrls({
    required LiveRoomDetail detail,
    required LivePlayQuality quality,
  }) async {
    var args = detail.data.toString();
    final data = quality.data;
    if (data is! DouyuPlayData) invalidPlayback(id);

    final urls = await collectPlaybackUrls<String>(data.cdns,
        (cdn) => getPlayUrl(detail.roomId, args, data.rate, cdn), id);
    return LivePlayUrl(urls: urls);
  }

  Future<String> getPlayUrl(
    String roomId,
    String args,
    int rate,
    String cdn,
  ) async {
    args += "&cdn=${Uri.encodeQueryComponent(cdn)}&rate=$rate";
    var result = await HttpClient.instance.postJson(
      "https://www.douyu.com/lapi/live/getH5Play/$roomId",
      data: args,
      header: {
        'referer': 'https://www.douyu.com/$roomId',
        'user-agent':
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/114.0.0.0 Safari/537.36 Edg/114.0.1823.43",
      },
      formUrlEncoded: true,
    );

    final data = playbackData(result, id, codeKey: 'error');
    if (data['rtmp_url'] is! String || data['rtmp_live'] is! String ||
        (data['rtmp_live'] as String).isEmpty) {
      invalidPlayback(id);
    }
    return playbackUrl('${data["rtmp_url"]}/${HtmlUnescape().convert(data["rtmp_live"])}', id);
  }

  @override
  Future<LiveCategoryResult> getRecommendRooms({int page = 1}) async {
    var result = await HttpClient.instance.getJson(
      "https://www.douyu.com/japi/weblist/apinc/allpage/6/$page",
      queryParameters: {},
    );

    var items = <LiveRoomItem>[];
    for (var item in result['data']['rl']) {
      if (item["type"] != 1) {
        continue;
      }
      var roomItem = LiveRoomItem(
        cover: item['rs16'].toString(),
        online: item['ol'],
        roomId: item['rid'].toString(),
        title: item['rn'].toString(),
        userName: item['nn'].toString(),
      );
      items.add(roomItem);
    }
    var hasMore = page < result['data']['pgcnt'];
    return LiveCategoryResult(hasMore: hasMore, items: items);
  }

  @override
  Future<LiveRoomDetail> getRoomDetail({required String roomId}) =>
      _roomDetail(roomId, includeTime: true);

  @override
  Future<LiveRoomDetail> getPlaybackDetail({required String roomId}) =>
      _roomDetail(roomId, includeTime: false);

  Future<LiveRoomDetail> _roomDetail(
    String roomId, {
    required bool includeTime,
  }) async {
    final room = await _getRoomInfo(roomId);
    final live = LiveStatusParser.douyu(room);
    final replay = room['videoLoop'] == 1;
    final realId = room['room_id']?.toString() ?? roomId;
    String? showTime;
    String? signed;
    if (live || replay) {
      // The start time is optional. It must not prevent a working signed URL.
      final time = live && includeTime
          ? _startTime(realId)
          : Future<String?>.value();
      final script = await HttpClient.instance.getText(
        'https://www.douyu.com/swf_api/homeH5Enc?rids=$roomId',
        header: {
          'referer': 'https://www.douyu.com/$roomId',
          'user-agent':
              'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/114.0.0.0 Safari/537.36 Edg/114.0.1823.43',
        },
      );
      final data = playbackMap(json.decode(script), id)['data'];
      final source = playbackMap(data, id)['room$roomId'];
      if (source is! String || source.isEmpty) invalidPlayback(id);
      RequestContext.current?.check();
      signed = await DouyuSign.getSign(source, realId);
      showTime = await time;
      RequestContext.current?.check();
    }
    return LiveRoomDetail(
      cover: room['room_pic']?.toString() ?? '',
      online:
          int.tryParse(
            optionalPlaybackMap(room['room_biz_all'])['hot']?.toString() ?? '',
          ) ??
          0,
      roomId: realId,
      title: room['room_name']?.toString() ?? '',
      userName: room['owner_name']?.toString() ?? '',
      userAvatar: room['owner_avatar']?.toString() ?? '',
      introduction: room['show_details']?.toString() ?? '',
      notice: '',
      status: live,
      danmakuData: realId,
      data: signed,
      url: 'https://www.douyu.com/$roomId',
      isRecord: replay,
      showTime: showTime,
    );
  }

  @override
  Future<String?> resolveLiveStartTime(LiveRoomDetail detail) async {
    if (!detail.status || detail.showTime != null) return detail.showTime;
    return _startTime(detail.roomId);
  }

  Future<String?> _startTime(String roomId) async {
    try {
      final request = RequestContext.child(timeout: const Duration(seconds: 2));
      final info = await request.run(
        () => HttpClient.instance.getJson(
          'https://www.douyu.com/swf_api/h5room/$roomId',
          header: {
            'referer': 'https://www.douyu.com/$roomId',
            'user-agent':
                'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/114.0.0.0 Safari/537.36 Edg/114.0.1823.43',
          },
        ),
      );
      return playbackStartSeconds(info['data']?['show_time']);
    } catch (_) {
      // This optional request has a separate token from the signing request.
      return null;
    }
  }

  @override
  Future<LiveSearchRoomResult> searchRooms(
    String keyword, {
    int page = 1,
  }) async {
    var did = generateRandomString(32);
    var result = await HttpClient.instance.getJson(
      "https://www.douyu.com/japi/search/api/searchShow",
      queryParameters: {"kw": keyword, "page": page, "pageSize": 20},
      header: {
        'User-Agent':
            'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/114.0.0.0 Safari/537.36 Edg/114.0.1823.51',
        'referer': 'https://www.douyu.com/search/',
        'Cookie': 'dy_did=$did;acf_did=$did',
      },
    );
    if (result['error'] != 0) {
      throw Exception(result['msg']);
    }
    var items = <LiveRoomItem>[];
    for (var item in result["data"]["relateShow"]) {
      var roomItem = LiveRoomItem(
        roomId: item["rid"].toString(),
        title: item["roomName"].toString(),
        cover: item["roomSrc"].toString(),
        userName: item["nickName"].toString(),
        online: parseHotNum(item["hot"].toString()),
      );
      items.add(roomItem);
    }
    var hasMore = result["data"]["relateShow"].isNotEmpty;
    return LiveSearchRoomResult(hasMore: hasMore, items: items);
  }

  Future<Map> _getRoomInfo(String roomId) async {
    var result = await HttpClient.instance.getJson(
      "https://www.douyu.com/betard/$roomId",
      queryParameters: {},
      header: {
        'referer': 'https://www.douyu.com/$roomId',
        'user-agent':
            'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/114.0.0.0 Safari/537.36 Edg/114.0.1823.43',
      },
    );
    try {
      final root = playbackMap(
        result is String ? json.decode(result) : result,
        id,
      );
      return playbackMap(root['room'], id);
    } on FormatException {
      invalidPlayback(id);
    }
  }

  //生成指定长度的16进制随机字符串
  String generateRandomString(int length) {
    var random = Random.secure();
    var values = List<int>.generate(length, (i) => random.nextInt(16));
    StringBuffer stringBuffer = StringBuffer();
    for (var item in values) {
      stringBuffer.write(item.toRadixString(16));
    }
    return stringBuffer.toString();
  }

  @override
  Future<LiveSearchAnchorResult> searchAnchors(
    String keyword, {
    int page = 1,
  }) async {
    var did = generateRandomString(32);
    var result = await HttpClient.instance.getJson(
      "https://www.douyu.com/japi/search/api/searchUser",
      queryParameters: {
        "kw": keyword,
        "page": page,
        "pageSize": 20,
        "filterType": 1,
      },
      header: {
        'User-Agent':
            'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/114.0.0.0 Safari/537.36 Edg/114.0.1823.51',
        'referer': 'https://www.douyu.com/search/',
        'Cookie': 'dy_did=$did;acf_did=$did',
      },
    );

    var items = <LiveAnchorItem>[];
    for (var item in result["data"]["relateUser"]) {
      var liveStatus =
          (int.tryParse(item["anchorInfo"]["isLive"].toString()) ?? 0) == 1;
      var roomType =
          (int.tryParse(item["anchorInfo"]["roomType"].toString()) ?? 0);
      var roomItem = LiveAnchorItem(
        roomId: item["anchorInfo"]["rid"].toString(),
        avatar: item["anchorInfo"]["avatar"].toString(),
        userName: item["anchorInfo"]["nickName"].toString(),
        liveStatus: liveStatus && roomType == 0,
        statusKnown: const {
          '0',
          '1',
        }.contains(item["anchorInfo"]["isLive"].toString()),
      );
      items.add(roomItem);
    }
    var hasMore = result["data"]["relateUser"].isNotEmpty;
    return LiveSearchAnchorResult(hasMore: hasMore, items: items);
  }

  @override
  Future<bool> getLiveStatus({required String roomId}) async {
    var roomInfo = await _getRoomInfo(roomId);
    return LiveStatusParser.douyu(roomInfo);
  }

  @override
  Future<LiveRoomStatus> getRoomStatusSnapshot({required String roomId}) async {
    final room = await _getRoomInfo(roomId);
    final live = LiveStatusParser.douyu(room);
    if (!live) return const LiveRoomStatus(live: false);
    // Status and start time do not need homeH5Enc or a signing JS runtime.
    final time = await _startTime(room['room_id']?.toString() ?? roomId);
    RequestContext.current?.check();
    return LiveRoomStatus(live: true, showTime: time);
  }

  int parseHotNum(String hn) {
    try {
      var num = double.parse(hn.replaceAll("万", ""));
      if (hn.contains("万")) {
        num *= 10000;
      }
      return num.round();
    } catch (_) {
      return -999;
    }
  }

  @override
  Future<List<LiveSuperChatMessage>> getSuperChatMessage({
    required String roomId,
  }) {
    //尚不支持
    return Future.value([]);
  }
}

class DouyuPlayData {
  final int rate;
  final List<String> cdns;
  DouyuPlayData(this.rate, this.cdns);
}
