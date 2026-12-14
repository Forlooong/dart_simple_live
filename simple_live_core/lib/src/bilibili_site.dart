import 'dart:convert';

import 'package:simple_live_core/src/common/core_error.dart';
import 'package:simple_live_core/src/common/playback_response.dart';
import 'package:simple_live_core/src/common/request_context.dart';

import 'package:crypto/crypto.dart';
import 'package:simple_live_core/src/common/convert_helper.dart';
import 'package:simple_live_core/src/common/http_client.dart';
import 'package:simple_live_core/src/common/live_status_parser.dart';
import 'package:simple_live_core/src/danmaku/bilibili_danmaku.dart';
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

class BiliBiliSite extends LiveSite {
  @override
  String id = "bilibili";

  @override
  String name = "哔哩哔哩直播";

  String _cookie = "";
  String get cookie => _cookie;
  set cookie(String value) {
    if (_cookie == value) return;
    _cookie = value;
    invalidateStatusCache();
  }
  int userId = 0;

  @override
  LiveDanmaku getDanmaku() => BiliBiliDanmaku();

  static const String kDefaultUserAgent =
      "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36 Edg/126.0.0.0";
  static const String kDefaultReferer = "https://live.bilibili.com/";

  String buvid3 = "";
  String buvid4 = "";
  String accessId = "";
  Future<void>? _buvidLoading;

  Future<void> _loadBuvid() async {
    try {
      final buvidInfo = await RequestContext().run(getBuvid);
      buvid3 = buvidInfo['b_3'] ?? '';
      buvid4 = buvidInfo['b_4'] ?? '';
    } finally {
      _buvidLoading = null;
    }
  }

  Future<Map<String, String>> getHeader() => _getHeader();

  Future<Map<String, String>> _getHeader({
    bool useRequestDeadline = false,
  }) async {
    if (buvid3.isEmpty && !cookie.contains('buvid3=')) {
      if (useRequestDeadline) {
        final info = await getBuvid(reportBlockingError: true);
        buvid3 = info['b_3'] ?? '';
        buvid4 = info['b_4'] ?? '';
      } else {
        await (_buvidLoading ??= _loadBuvid());
      }
      RequestContext.current?.check();
    }
    return cookie.isEmpty
        ? {
            "user-agent": kDefaultUserAgent,
            "referer": kDefaultReferer,
            "cookie": 'buvid3=$buvid3;buvid4=$buvid4;',
          }
        : {
            "cookie": cookie.contains("buvid3")
                ? cookie
                : "$cookie;buvid3=$buvid3;buvid4=$buvid4;",
            "user-agent": kDefaultUserAgent,
            "referer": kDefaultReferer,
          };
  }

  @override
  Future<List<LiveCategory>> getCategores() async {
    List<LiveCategory> categories = [];
    var result = await HttpClient.instance.getJson(
      "https://api.live.bilibili.com/room/v1/Area/getList",
      queryParameters: {
        "need_entrance": 1,
        "parent_id": 0,
      },
      header: await getHeader(),
    );
    for (var item in result["data"]) {
      List<LiveSubCategory> subs = [];
      for (var subItem in item["list"]) {
        var subCategory = LiveSubCategory(
          id: subItem["id"].toString(),
          name: asT<String?>(subItem["name"]) ?? "",
          parentId: asT<String?>(subItem["parent_id"]) ?? "",
          pic: "${asT<String?>(subItem["pic"]) ?? ""}@100w.png",
        );
        subs.add(subCategory);
      }
      var category = LiveCategory(
        children: subs,
        id: item["id"].toString(),
        name: asT<String?>(item["name"]) ?? "",
      );
      categories.add(category);
    }
    return categories;
  }

  @override
  Future<LiveCategoryResult> getCategoryRooms(LiveSubCategory category,
      {int page = 1}) async {
    const baseUrl =
        "https://api.live.bilibili.com/xlive/web-interface/v1/second/getList";

    var url =
        "$baseUrl?platform=web&parent_area_id=${category.parentId}&area_id=${category.id}&sort_type=&page=$page&w_webid=${await getAccessId()}";

    var queryParams = await getWbiSign(url);

    var result = await HttpClient.instance.getJson(
      baseUrl,
      queryParameters: queryParams,
      header: await getHeader(),
    );

    var hasMore = result["data"]["has_more"] == 1;
    var items = <LiveRoomItem>[];
    for (var item in result["data"]["list"]) {
      var roomItem = LiveRoomItem(
        roomId: item["roomid"].toString(),
        title: item["title"].toString(),
        cover: "${item["cover"]}@400w.jpg",
        userName: item["uname"].toString(),
        online: int.tryParse(item["online"].toString()) ?? 0,
      );
      items.add(roomItem);
    }
    return LiveCategoryResult(hasMore: hasMore, items: items);
  }

  @override
  Future<List<LivePlayQuality>> getPlayQualites(
      {required LiveRoomDetail detail}) async {
    List<LivePlayQuality> qualities = [];
    var result = await HttpClient.instance.getJson(
      "https://api.live.bilibili.com/xlive/web-room/v2/index/getRoomPlayInfo",
      queryParameters: {
        "room_id": detail.roomId,
        "protocol": "0,1",
        "format": "0,1,2",
        "codec": "0,1",
        "platform": "web",
      },
      header: await getHeader(),
    );
    final info = _playbackInfo(result);
    final qualitiesMap = <int, String>{};
    for (final value in playbackList(info['g_qn_desc'], id)) {
      final item = playbackMap(value, id);
      if (item['qn'] is! int || item['desc'] is! String) invalidPlayback(id);
      qualitiesMap[item['qn']] = item['desc'];
    }
    for (final codec in _playbackCodecs(info)) {
      final accepted = codec['accept_qn'];
      if (accepted is! List) continue;
      for (final qn in accepted.whereType<int>().toSet()) {
        qualities.add(
          LivePlayQuality(
            id: qn.toString(),
            quality: qualitiesMap[qn] ?? '未知清晰度',
            data: qn,
          ),
        );
      }
      if (qualities.isNotEmpty) break;
    }
    if (qualities.isEmpty) {
      throw CoreError('没有可用清晰度', kind: CoreErrorKind.noPlayableSource, site: id);
    }
    return qualities;
  }

  @override
  Future<LivePlayUrl> getPlayUrls(
      {required LiveRoomDetail detail,
      required LivePlayQuality quality}) async {
    List<String> urls = [];
    var result = await HttpClient.instance.getJson(
      "https://api.live.bilibili.com/xlive/web-room/v2/index/getRoomPlayInfo",
      queryParameters: {
        "room_id": detail.roomId,
        "protocol": "0,1",
        "format": "0,2",
        "codec": "0",
        "platform": "web",
        "qn": quality.data,
      },
      header: await getHeader(),
    );
    final unique = <String>{};
    var malformed = false;
    for (final codec in _playbackCodecs(_playbackInfo(result))) {
      final baseUrl = codec['base_url'];
      final hosts = codec['url_info'];
      if (baseUrl is! String || !baseUrl.startsWith('/') || hosts is! List) {
        malformed = true;
        continue;
      }
      for (final item in hosts) {
        if (item is! Map ||
            item['host'] is! String ||
            item['extra'] is! String) {
          malformed = true;
          continue;
        }
        final url = validPlaybackUrl('${item["host"]}$baseUrl${item["extra"]}');
        if (url == null) {
          malformed = true;
          continue;
        }
        unique.add(url);
      }
    }
    if (unique.isEmpty && malformed) invalidPlayback(id);
    urls = unique.toList();
    if (urls.isEmpty) {
      throw CoreError('没有可用播放线路', kind: CoreErrorKind.noPlayableSource, site: id);
    }
    // Stable partition: preserve the server order within each CDN class.
    final ordinary = <String>[];
    final mcdn = <String>[];
    for (final url in urls) {
      (Uri.parse(url).host.contains('mcdn') ? mcdn : ordinary).add(url);
    }
    urls = [...ordinary, ...mcdn];
    return LivePlayUrl(
      urls: urls,
      headers: {
        "referer": "https://live.bilibili.com",
        "user-agent":
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/115.0.0.0 Safari/537.36 Edg/115.0.1901.188"
      },
    );
  }

  Map _playbackInfo(dynamic result) {
    final data = playbackData(result, id);
    if (data['live_status'] == 0) {
      throw CoreError('主播已下播', kind: CoreErrorKind.offline, site: id);
    }
    final info = data['playurl_info'];
    if (info == null || (info is Map && info['playurl'] == null)) {
      throw CoreError('没有可用播放线路', kind: CoreErrorKind.noPlayableSource, site: id);
    }
    return playbackMap(playbackMap(info, id)['playurl'], id);
  }

  Iterable<Map> _playbackCodecs(Map info) sync* {
    final streams = playbackList(info['stream'], id);
    var malformed = false;
    var yielded = false;
    for (final stream in streams) {
      if (stream is! Map || stream['format'] is! List) {
        malformed = true;
        continue;
      }
      for (final format in stream['format']) {
        if (format is! Map || format['codec'] is! List) {
          malformed = true;
          continue;
        }
        for (final codec in format['codec']) {
          if (codec is! Map) {
            malformed = true;
            continue;
          }
          yielded = true;
          yield codec;
        }
      }
    }
    if (malformed && !yielded) invalidPlayback(id);
  }

  @override
  Future<LiveCategoryResult> getRecommendRooms({int page = 1}) async {
    const baseUrl =
        "https://api.live.bilibili.com/xlive/web-interface/v1/second/getListByArea";
    var url = "$baseUrl?platform=web&sort=online&page_size=30&page=$page";

    var queryParams = await getWbiSign(url);

    var result = await HttpClient.instance.getJson(
      baseUrl,
      queryParameters: queryParams,
      header: await getHeader(),
    );

    var hasMore = (result["data"]["list"] as List).isNotEmpty;
    var items = <LiveRoomItem>[];
    for (var item in result["data"]["list"]) {
      var roomItem = LiveRoomItem(
        roomId: item["roomid"].toString(),
        title: item["title"].toString(),
        cover: "${item["cover"]}@400w.jpg",
        userName: item["uname"].toString(),
        online: int.tryParse(item["online"].toString()) ?? 0,
      );
      items.add(roomItem);
    }
    return LiveCategoryResult(hasMore: hasMore, items: items);
  }

  @override
  Future<LiveRoomDetail> getRoomDetail({required String roomId}) =>
      _roomDetail(roomId, includeChat: true);

  @override
  Future<LiveRoomDetail> getPlaybackDetail({required String roomId}) =>
      _roomDetail(roomId, includeChat: false);

  Future<LiveRoomDetail> _roomDetail(
    String roomId, {
    required bool includeChat,
  }) async {
    final info = await getRoomInfo(roomId: roomId);
    final room = playbackMap(info['room_info'], id);
    final realId = int.tryParse(room['room_id'].toString());
    if (realId == null || realId <= 0) invalidPlayback(id);
    final live = LiveStatusParser.bilibili({'data': room});
    final anchor = optionalPlaybackMap(
      optionalPlaybackMap(info['anchor_info'])['base_info'],
    );
    final avatar = anchor['face']?.toString() ?? '';
    BiliBiliDanmakuArgs? chat;
    if (includeChat) {
      try {
        chat = await _loadDanmakuArgs(realId);
      } catch (error) {
        RequestContext.current?.check();
        if (error is CoreError && error.kind == CoreErrorKind.cancelled) {
          rethrow;
        }
        // Legacy detail callers can still play when only chat is unavailable.
      }
    }
    return LiveRoomDetail(
      roomId: realId.toString(),
      title: room['title']?.toString() ?? '',
      cover: room['cover']?.toString() ?? '',
      userName: anchor['uname']?.toString() ?? '',
      userAvatar: avatar.isEmpty ? '' : '$avatar@100w.jpg',
      online: int.tryParse(room['online']?.toString() ?? '') ?? 0,
      status: live,
      url: "https://live.bilibili.com/$roomId",
      introduction: room['description']?.toString() ?? '',
      notice: "",
      danmakuData: chat,
      showTime: live ? playbackStartSeconds(room['live_start_time']) : null,
    );
  }

  @override
  Future<BiliBiliDanmakuArgs> getDanmakuArgs(LiveRoomDetail detail) async {
    final existing = detail.danmakuData;
    if (existing is BiliBiliDanmakuArgs) return existing;
    return _loadDanmakuArgs(int.parse(detail.roomId));
  }

  Future<BiliBiliDanmakuArgs> _loadDanmakuArgs(int realId) async {
    const endpoint =
        'https://api.live.bilibili.com/xlive/web-room/v1/index/getDanmuInfo';
    final result = await HttpClient.instance.getJson(
      endpoint,
      queryParameters: await getWbiSign('$endpoint?id=$realId'),
      header: await getHeader(),
    );
    final data = playbackMap(result['data'], id);
    final token = data['token'];
    if (token is! String || token.isEmpty) invalidPlayback(id);
    final hosts = data['host_list'];
    final server = hosts is List
        ? hosts
              .whereType<Map>()
              .map((e) => e['host'])
              .whereType<String>()
              .where((host) => host.isNotEmpty)
              .firstOrNull
        : null;
    return BiliBiliDanmakuArgs(
      roomId: realId,
      uid: userId,
      token: token,
      serverHost: server ?? 'broadcastlv.chat.bilibili.com',
      buvid: buvid3,
      cookie: cookie,
    );
  }

  Future<Map<String, dynamic>> getRoomInfo({required String roomId}) async {
    var url =
        "https://api.live.bilibili.com/xlive/web-room/v1/index/getInfoByRoom?room_id=$roomId";
    var queryParams = await getWbiSign(url);
    var result = await HttpClient.instance.getJson(
      "https://api.live.bilibili.com/xlive/web-room/v1/index/getInfoByRoom",
      queryParameters: queryParams,
      header: await getHeader(),
    );
    final root = playbackMap(result, id);
    final data = root.containsKey('code')
        ? playbackData(root, id)
        : playbackMap(root['data'], id);
    return data.cast<String, dynamic>();
  }

  @override
  Future<LiveSearchRoomResult> searchRooms(
    String keyword, {
    int page = 1,
  }) async {
    var result = await HttpClient.instance.getJson(
      "https://api.bilibili.com/x/web-interface/search/type?context=&search_type=live&cover_type=user_cover",
      queryParameters: {
        "order": "",
        "keyword": keyword,
        "category_id": "",
        "__refresh__": "",
        "_extra": "",
        "highlight": 0,
        "single_column": 0,
        "page": page,
      },
      header: await _statusHeader(),
    );

    var items = <LiveRoomItem>[];
    for (var item in result["data"]["result"]["live_room"] ?? []) {
      var title = item["title"].toString();
      //移除title中的<em></em>标签
      title = title.replaceAll(RegExp(r"<.*?em.*?>"), "");
      var roomItem = LiveRoomItem(
        roomId: item["roomid"].toString(),
        title: title,
        cover: "https:${item["cover"]}@400w.jpg",
        userName: item["uname"].toString(),
        online: int.tryParse(item["online"].toString()) ?? 0,
        liveStatus: item['live_status'] is int
            ? item['live_status'] == 1
            : null,
      );
      items.add(roomItem);
    }
    return LiveSearchRoomResult(hasMore: items.length >= 40, items: items);
  }

  @override
  Future<LiveSearchAnchorResult> searchAnchors(
    String keyword, {
    int page = 1,
  }) async {
    var result = await HttpClient.instance.getJson(
      "https://api.bilibili.com/x/web-interface/search/type?context=&search_type=live_user&cover_type=user_cover",
      queryParameters: {
        "order": "",
        "keyword": keyword,
        "category_id": "",
        "__refresh__": "",
        "_extra": "",
        "highlight": 0,
        "single_column": 0,
        "page": page,
      },
      header: await _statusHeader(),
    );

    var items = <LiveAnchorItem>[];
    for (var item in result["data"]["result"] ?? []) {
      var uname = item["uname"].toString();
      //移除title中的<em></em>标签
      uname = uname.replaceAll(RegExp(r"<.*?em.*?>"), "");
      var anchorItem = LiveAnchorItem(
        roomId: item["roomid"].toString(),
        avatar: "https:${item["uface"]}@400w.jpg",
        userName: uname,
        liveStatus: item['is_live'] == true || item['is_live'] == 1,
        statusKnown: const {true, false, 0, 1}.contains(item['is_live']),
      );
      items.add(anchorItem);
    }
    return LiveSearchAnchorResult(hasMore: items.length >= 40, items: items);
  }

  @override
  Future<bool> getLiveStatus({required String roomId}) async {
    var result = await HttpClient.instance.getJson(
      "https://api.live.bilibili.com/room/v1/Room/get_info",
      queryParameters: {"room_id": roomId},
      header: await _statusHeader(),
    );
    return LiveStatusParser.bilibili(result);
  }

  Future<Map<String, String>> _statusHeader() => RequestContext.current == null
      ? getHeader()
      : _getHeader(useRequestDeadline: true);

  @override
  Future<LiveRoomStatus> getRoomStatusSnapshot({required String roomId}) async {
    final data = await getRoomInfo(roomId: roomId);
    final room = data['room_info'];
    final live = LiveStatusParser.bilibili({'data': room});
    return LiveRoomStatus(
      live: live,
      showTime: live ? playbackStartSeconds(room['live_start_time']) : null,
    );
  }

  @override
  Future<List<LiveSuperChatMessage>> getSuperChatMessage(
      {required String roomId}) async {
    var result = await HttpClient.instance.getJson(
      "https://api.live.bilibili.com/av/v1/SuperChat/getMessageList",
      queryParameters: {
        "room_id": roomId,
      },
      header: await getHeader(),
    );
    List<LiveSuperChatMessage> ls = [];
    for (var item in result["data"]?["list"] ?? []) {
      var message = LiveSuperChatMessage(
        backgroundBottomColor: item["background_bottom_color"].toString(),
        backgroundColor: item["background_color"].toString(),
        endTime: DateTime.fromMillisecondsSinceEpoch(
          item["end_time"] * 1000,
        ),
        face: "${item["user_info"]["face"]}@200w.jpg",
        message: item["message"].toString(),
        price: item["price"],
        startTime: DateTime.fromMillisecondsSinceEpoch(
          item["start_time"] * 1000,
        ),
        userName: item["user_info"]["uname"].toString(),
      );
      ls.add(message);
    }
    return ls;
  }

  /// 获取 buvid3 和 buvid4
  /// 返回buvid3和buvid4
  /// ``` json
  /// {
  ///   "b_3": "buvid3",
  ///   "b_4": "buvid4",
  /// }
  /// ```
  Future<Map> getBuvid({bool reportBlockingError = false}) async {
    try {
      if (cookie.contains("buvid3")) {
        return {
          "b_3": RegExp(r"buvid3=(.*?);").firstMatch(cookie)?.group(1) ?? "",
          "b_4": RegExp(r"buvid4=(.*?);").firstMatch(cookie)?.group(1) ?? "",
        };
      }

      var result = await HttpClient.instance.getJson(
        "https://api.bilibili.com/x/frontend/finger/spi",
        queryParameters: {},
        header: {
          "user-agent": kDefaultUserAgent,
          "referer": kDefaultReferer,
          "cookie": cookie,
        },
      );
      return result["data"];
    } catch (e) {
      if (reportBlockingError) {
        RequestContext.current?.check();
        if (e is CoreError &&
            (e.kind == CoreErrorKind.rateLimited ||
                e.kind == CoreErrorKind.authRequired)) {
          rethrow;
        }
      }
      return {"b_3": "", "b_4": ""};
    }
  }

  static String kImgKey = '';
  static String kSubKey = '';
  static const List<int> mixinKeyEncTab = [
    46,
    47,
    18,
    2,
    53,
    8,
    23,
    32,
    15,
    50,
    10,
    31,
    58,
    3,
    45,
    35,
    27,
    43,
    5,
    49,
    33,
    9,
    42,
    19,
    29,
    28,
    14,
    39,
    12,
    38,
    41,
    13,
    37,
    48,
    7,
    16,
    24,
    55,
    40,
    61,
    26,
    17,
    0,
    1,
    60,
    51,
    30,
    4,
    22,
    25,
    54,
    21,
    56,
    59,
    6,
    63,
    57,
    62,
    11,
    36,
    20,
    34,
    44,
    52
  ];
  Future<(String, String)> getWbiKeys() async {
    if (kImgKey.isNotEmpty && kSubKey.isNotEmpty) {
      return (kImgKey, kSubKey);
    }
    // 获取最新的 img_key 和 sub_key
    var resp = await HttpClient.instance.getJson(
      'https://api.bilibili.com/x/web-interface/nav',
      header: await getHeader(),
    );

    var imgUrl = resp["data"]["wbi_img"]["img_url"].toString();
    var subUrl = resp["data"]["wbi_img"]["sub_url"].toString();
    var imgKey = imgUrl.substring(imgUrl.lastIndexOf('/') + 1).split('.').first;
    var subKey = subUrl.substring(subUrl.lastIndexOf('/') + 1).split('.').first;

    kImgKey = imgKey;
    kSubKey = subKey;

    return (imgKey, subKey);
  }

  String getMixinKey(String origin) {
    // 对 imgKey 和 subKey 进行字符顺序打乱编码
    return mixinKeyEncTab.fold("", (s, i) => s + origin[i]).substring(0, 32);
  }

  Future<Map<String, String>> getWbiSign(String url) async {
    var (imgKey, subKey) = await getWbiKeys();

    // 为请求参数进行 wbi 签名
    var mixinKey = getMixinKey(imgKey + subKey);
    var currentTime = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    var queryParams = Map<String, String>.from(Uri.parse(url).queryParameters);

    queryParams["wts"] = currentTime.toString(); // 添加 wts 字段

    //按照 key 重排参数
    Map<String, String> map = {};
    var sortedKeys = queryParams.keys.toList()..sort();
    for (var key in sortedKeys) {
      var value = queryParams[key]!;
      // 过滤 value 中的 "!'()*" 字符
      map[key] = value
          .toString()
          .split('')
          .where((c) => "!'()*".contains(c) == false)
          .join('');
    }

    var query = map.keys
        .map((key) => "$key=${Uri.encodeQueryComponent(map[key]!)}")
        .join("&");
    var wbiSign = md5.convert(utf8.encode("$query$mixinKey")).toString();
    queryParams["w_rid"] = wbiSign;
    return queryParams;
  }

  Future<String> getAccessId() async {
    if (accessId.isNotEmpty) {
      return accessId;
    }

    // 获取 access_id
    var resp = await HttpClient.instance.getText(
      "https://live.bilibili.com/lol",
      queryParameters: {},
      header: await getHeader(),
    );
    var id = RegExp(r'"access_id":"(.*?)"')
        .firstMatch(resp)
        ?.group(1)
        ?.replaceAll("\\", "");
    accessId = id ?? "";
    return accessId;
  }
}
