import 'dart:convert';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:simple_live_core/src/common/playback_response.dart';

import 'package:simple_live_core/src/common/live_status_parser.dart';

import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_core/src/common/http_client.dart';
import 'package:crypto/crypto.dart';
import 'package:simple_live_core/src/model/tars/get_cdn_token_ex_req.dart';
import 'package:simple_live_core/src/model/tars/get_cdn_token_ex_resp.dart';
import 'package:simple_live_core/src/model/tars/huya_user_id.dart';
import 'package:tars_dart/tars/net/base_tars_http.dart';

class HuyaSite extends LiveSite {
  static const baseUrl = "https://m.huya.com/";
  final String kUserAgent =
      "Mozilla/5.0 (Linux; Android 11; Pixel 5) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/90.0.4430.91 Mobile Safari/537.36 Edg/117.0.0.0";

  static const String HYSDK_UA =
      "HYSDK(Windows, 30000002)_APP(pc_exe&7060000&official)_SDK(trans&2.32.3.5646)";

  static const Map<String, String> requestHeaders =  {
      'Origin': baseUrl,
      'Referer': baseUrl,
      'User-Agent': HYSDK_UA,
  };

  final BaseTarsHttp tupClient =
  BaseTarsHttp("http://wup.huya.com", "liveui", headers: requestHeaders);

  String? playUserAgent;
  @override
  String id = "huya";

  @override
  String name = "虎牙直播";

  @override
  LiveDanmaku getDanmaku() => HuyaDanmaku();

  @override
  Future<List<LiveCategory>> getCategores() async {
    List<LiveCategory> categories = [
      LiveCategory(id: "1", name: "网游", children: []),
      LiveCategory(id: "2", name: "单机", children: []),
      LiveCategory(id: "8", name: "娱乐", children: []),
      LiveCategory(id: "3", name: "手游", children: []),
    ];

    for (var item in categories) {
      var items = await getSubCategores(item.id);
      item.children.addAll(items);
    }
    return categories;
  }

  Future<List<LiveSubCategory>> getSubCategores(String id) async {
    var result = await HttpClient.instance.getJson(
      "https://live.cdn.huya.com/liveconfig/game/bussLive",
      queryParameters: {
        "bussType": id,
      },
    );

    List<LiveSubCategory> subs = [];
    for (var item in result["data"]) {
      var gid = "";

      if (item["gid"] is Map) {
        gid = item["gid"]["value"].toString().split(",").first;
      } else if (item["gid"] is double) {
        gid = item["gid"].toInt().toString();
      } else if (item["gid"] is int) {
        gid = item["gid"].toString();
      } else {
        gid = item["gid"].toString();
      }

      var subCategory = LiveSubCategory(
        id: gid,
        name: item["gameFullName"].toString(),
        parentId: id,
        pic: "https://huyaimg.msstatic.com/cdnimage/game/$gid-MS.jpg",
      );
      subs.add(subCategory);
    }

    return subs;
  }

  @override
  Future<LiveCategoryResult> getCategoryRooms(LiveSubCategory category,
      {int page = 1}) async {
    var resultText = await HttpClient.instance.getJson(
      "https://www.huya.com/cache.php",
      queryParameters: {
        "m": "LiveList",
        "do": "getLiveListByPage",
        "tagAll": 0,
        "gameId": category.id,
        "page": page
      },
    );
    var result = json.decode(resultText);
    var items = <LiveRoomItem>[];
    for (var item in result["data"]["datas"]) {
      var cover = item["screenshot"].toString();
      if (!cover.contains("?")) {
        cover += "?x-oss-process=style/w338_h190&";
      }
      var title = item["introduction"]?.toString() ?? "";
      if (title.isEmpty) {
        title = item["roomName"]?.toString() ?? "";
      }

      var roomItem = LiveRoomItem(
        roomId: item["profileRoom"].toString(),
        title: title,
        cover: cover,
        userName: item["nick"].toString(),
        online: int.tryParse(item["totalCount"].toString()) ?? 0,
      );
      items.add(roomItem);
    }
    var hasMore = result["data"]["page"] < result["data"]["totalPage"];
    return LiveCategoryResult(hasMore: hasMore, items: items);
  }

  @override
  Future<List<LivePlayQuality>> getPlayQualites({
    required LiveRoomDetail detail,
  }) async {
    final data = detail.data;
    if (data is! HuyaUrlDataModel) invalidPlayback(id);
    if (data.lines.isEmpty) {
      throw CoreError(
        '没有可用播放线路',
        kind: CoreErrorKind.noPlayableSource,
        site: id,
      );
    }
    final rates = data.bitRates.isEmpty
        ? [
            HuyaBitRateModel(name: '原画', bitRate: 0),
            HuyaBitRateModel(name: '高清', bitRate: 2000),
          ]
        : data.bitRates;
    final seen = <int>{};
    return [
      for (final item in rates)
        if (seen.add(item.bitRate))
          LivePlayQuality(
            id: item.bitRate.toString(),
            data: {'urls': data.lines, 'bitRate': item.bitRate},
            quality: item.name,
          ),
    ];
  }

  // 每次访问播放虎牙都需要获取一次，不太合理，倾向于在客户端获取保存替换
  Future<String> getHuYaUA() async {
    if (playUserAgent != null) {
      return playUserAgent!;
    }
    try {
      var result = await HttpClient.instance.getJson(
        "https://github.iill.moe/xiaoyaocz/dart_simple_live/master/assets/play_config.json",
        queryParameters: {
          "ts": DateTime.now().millisecondsSinceEpoch,
        },
      );
      playUserAgent = json.decode(result)['huya']['user_agent'];
    } catch (e) {
      CoreLog.error(e);
    }
    return playUserAgent ?? HYSDK_UA;
  }

  @override
  Future<LivePlayUrl> getPlayUrls(
      {required LiveRoomDetail detail,
      required LivePlayQuality quality}) async {
    final data = playbackMap(quality.data, id);
    final lines = playbackList(data['urls'], id);
    final rate = data['bitRate'];
    if (rate is! int) invalidPlayback(id);
    // The token endpoint only receives the stream name. A CDN may change
    // while the stream name stays the same. Never reuse across selections.
    final tokens = <String, Future<String>>{};
    final candidates = lines
        .whereType<HuyaLineModel>()
        .where(
          (line) =>
              line.streamName.isNotEmpty && validPlaybackUrl(line.line) != null,
        )
        .toList();
    if (lines.isNotEmpty && candidates.isEmpty) invalidPlayback(id);
    final ls = await collectPlaybackUrls<HuyaLineModel>(candidates, (
      line,
    ) async {
      final token = await tokens.putIfAbsent(
        line.streamName,
        () => getCndTokenInfoEx(line.streamName),
      );
      return _buildPlayUrl(line, rate, token);
    }, id);
    return LivePlayUrl(urls: ls, headers: {"user-agent": HYSDK_UA});
  }

  Future<String> getPlayUrl(HuyaLineModel line, int bitRate) async =>
      _buildPlayUrl(line, bitRate, await getCndTokenInfoEx(line.streamName));

  String _buildPlayUrl(HuyaLineModel line, int bitRate, String token) {
    final antiCode = buildAntiCode(line.streamName, line.presenterUid, token);
    var url = '${line.line}/${line.streamName}.flv?$antiCode&codec=264';
    if (bitRate > 0) {
      url += "&ratio=$bitRate";
    }
    return url;
  }

  // 构造 anticode, python转写
  /// [stream] streamname [presenterUid] 用户id [antiCode] 页面anti
  ///
  /// return ture anticode
  String buildAntiCode(String stream, int presenterUid, String antiCode) {
    var mapAnti = Uri(query: antiCode).queryParametersAll;
    if (!mapAnti.containsKey("fm")) {
      return antiCode;
    }

    var ctype = mapAnti["ctype"]?.first ?? "huya_pc_exe";
    var platformId = int.tryParse(mapAnti["t"]?.first ?? "0");

    bool isWap = platformId == 103;
    var clacStartTime = DateTime.now().millisecondsSinceEpoch;

    var seqId = presenterUid + clacStartTime;
    final secretHash =
        md5.convert(utf8.encode('$seqId|$ctype|$platformId')).toString();

    final convertUid = rotl64(presenterUid);
    final calcUid = isWap ? presenterUid : convertUid;
    final fm = Uri.decodeComponent(mapAnti['fm']!.first);
    final secretPrefix = utf8.decode(base64.decode(fm)).split('_').first;
    var wsTime = mapAnti['wsTime']!.first;
    final secretStr =
        '${secretPrefix}_${calcUid}_${stream}_${secretHash}_$wsTime';

    final wsSecret = md5.convert(utf8.encode(secretStr)).toString();

    final rnd = Random();
    final ct =
        ((int.parse(wsTime, radix: 16) + rnd.nextDouble()) * 1000).toInt();
    final uuid = (((ct % 1e10) + rnd.nextDouble()) * 1e3 % 0xffffffff)
        .toInt()
        .toString();
    final Map<String, dynamic> antiCodeRes = {
      'wsSecret': wsSecret,
      'wsTime': wsTime,
      'seqid': seqId,
      'ctype': ctype,
      'ver': '1',
      'fs': mapAnti['fs']!.first,
      'fm': Uri.encodeComponent(mapAnti['fm']!.first),
      't': platformId,
    };
    if (isWap) {
      antiCodeRes.addAll({
        'uid': presenterUid,
        'uuid': uuid,
      });
    } else {
      antiCodeRes['u'] = convertUid;
    }

    return antiCodeRes.entries.map((e) => '${e.key}=${e.value}').join('&');
  }

  /// return sFlvToken
  Future<String> getCndTokenInfoEx(String stream) async {
    var func = "getCdnTokenInfoEx";
    var tid = HuyaUserId();
    tid.sHuYaUA = "pc_exe&7060000&official";
    var tReq = GetCdnTokenExReq();
    tReq.tId = tid;
    tReq.sStreamName = stream;
    try {
      RequestContext.current?.check();
      var resp = await tupClient.tupRequest(func, tReq, GetCdnTokenExResp(),
          cancelToken: RequestContext.current?.cancelToken);
      if (resp.sFlvToken.isEmpty) invalidPlayback(id);
      return resp.sFlvToken;
    } on DioException catch (error) {
      throw CoreError.fromDio(error, site: id);
    }
  }

  @override
  Future<LiveCategoryResult> getRecommendRooms({int page = 1}) async {
    var resultText = await HttpClient.instance.getJson(
      "https://www.huya.com/cache.php",
      queryParameters: {
        "m": "LiveList",
        "do": "getLiveListByPage",
        "tagAll": 0,
        "page": page
      },
    );
    var result = json.decode(resultText);
    var items = <LiveRoomItem>[];
    for (var item in result["data"]["datas"]) {
      var cover = item["screenshot"].toString();
      if (!cover.contains("?")) {
        cover += "?x-oss-process=style/w338_h190&";
      }
      var title = item["introduction"]?.toString() ?? "";
      if (title.isEmpty) {
        title = item["roomName"]?.toString() ?? "";
      }

      var roomItem = LiveRoomItem(
        roomId: item["profileRoom"].toString(),
        title: title,
        cover: cover,
        userName: item["nick"].toString(),
        online: int.tryParse(item["totalCount"].toString()) ?? 0,
      );
      items.add(roomItem);
    }
    var hasMore = result["data"]["page"] < result["data"]["totalPage"];
    return LiveCategoryResult(hasMore: hasMore, items: items);
  }

  @override
  Future<LiveRoomDetail> getRoomDetail({required String roomId}) async {
    var roomInfo = await _getRoomInfo(roomId);
    final live = LiveStatusParser.huya(roomInfo);
    final room = playbackMap(roomInfo['roomInfo'], id);
    final tLiveInfo = playbackMap(room['tLiveInfo'] ?? const {}, id);
    final tProfileInfo = optionalPlaybackMap(room['tProfileInfo']);
    var title = tLiveInfo['sIntroduction']?.toString() ?? '';
    if (title.isEmpty) title = tLiveInfo['sRoomName']?.toString() ?? '';
    final huyaLines = <HuyaLineModel>[];
    final huyaBiterates = <HuyaBitRateModel>[];
    final stream = playbackMap(tLiveInfo['tLiveStreamInfo'] ?? const {}, id);
    final lines = optionalPlaybackMap(stream['vStreamInfo'])['value'];
    final streams = lines is List ? lines.whereType<Map>() : const <Map>[];
    final metadata = [...streams, tLiveInfo, roomInfo];
    // Only the current room's stream metadata is authoritative. Searching
    // the entire HTML can accidentally pick up a recommendation or replay.
    int channelId(String field, String legacy) {
      for (final source in metadata) {
        final value = int.tryParse(source[field]?.toString() ?? '');
        if (value != null && value > 0) return value;
      }
      return int.tryParse(roomInfo[legacy]?.toString() ?? '') ?? 0;
    }

    final topSid = channelId('lChannelId', 'topSid');
    final subSid = channelId('lSubChannelId', 'subSid');
    final presenter = channelId('lPresenterUid', 'presenterUid');
    for (final item in streams) {
      final url = validPlaybackUrl(item['sFlvUrl']);
      final name = item['sStreamName'];
      if (url == null || name is! String || name.isEmpty) continue;
      huyaLines.add(
        HuyaLineModel(
          line: url,
          lineType: HuyaLineType.flv,
          flvAntiCode: item['sFlvAntiCode']?.toString() ?? '',
          hlsAntiCode: item['sHlsAntiCode']?.toString() ?? '',
          streamName: name,
          cdnType: item['sCdnType']?.toString() ?? '',
          presenterUid: topSid,
        ),
      );
    }
    final rates = optionalPlaybackMap(stream['vBitRateInfo'])['value'];
    if (rates is List) {
      for (final item in rates.whereType<Map>()) {
        final name = item['sDisplayName'];
        final rate = item['iBitRate'];
        if (name is! String || name.contains('HDR') || rate is! int) continue;
        huyaBiterates.add(HuyaBitRateModel(bitRate: rate, name: name));
      }
    }

    final profile = optionalPlaybackMap(roomInfo['profileInfo']);
    return LiveRoomDetail(
      cover: tLiveInfo["sScreenshot"]?.toString() ?? '',
      online: int.tryParse(tLiveInfo['lTotalCount'].toString()) ?? 0,
      roomId: tLiveInfo['lProfileRoom']?.toString() ?? roomId,
      title: title,
      userName: tProfileInfo["sNick"]?.toString() ?? '',
      userAvatar: tProfileInfo["sAvatar180"]?.toString() ?? '',
      introduction: tLiveInfo["sIntroduction"]?.toString() ?? '',
      notice: roomInfo["welcomeText"]?.toString() ?? '',
      status: live,
      showTime: live ? playbackStartSeconds(tLiveInfo['iStartTime']) : null,
      data: HuyaUrlDataModel(
        url: _legacyLine(
          optionalPlaybackMap(roomInfo['roomProfile'])['liveLineUrl'],
        ),
        lines: huyaLines,
        bitRates: huyaBiterates,
        uid: getUid(t: 13, e: 10),
      ),
      danmakuData: HuyaDanmakuArgs(
        ayyuid: int.tryParse(tLiveInfo['lYyid']?.toString() ?? '') ?? 0,
        topSid: topSid,
        subSid: subSid,
        presenterUid:
            int.tryParse(profile['uid']?.toString() ?? '') ?? presenter,
      ),
      url: "https://www.huya.com/$roomId",
    );
  }

  // Some offline rooms omit this legacy field. Active CDN lines are separate.
  String _legacyLine(Object? encoded) {
    if (encoded is! String || encoded.isEmpty) return '';
    try {
      return 'https:${utf8.decode(base64.decode(encoded))}';
    } on FormatException {
      return '';
    }
  }

  Future<Map> _getRoomInfo(String roomId) async {
    var resultText = await HttpClient.instance.getText(
      "https://m.huya.com/$roomId",
      queryParameters: {},
      header: {
        "user-agent": kUserAgent,
      },
    );
    final state = RegExp(
      r'window\.HNF_GLOBAL_INIT\s*=\s*(\{[\s\S]*?\})\s*;?\s*</script\s*>',
      caseSensitive: false,
    ).firstMatch(resultText)?.group(1);
    if (state == null) invalidPlayback(id);
    final Map jsonObj;
    try {
      jsonObj = playbackMap(
        json.decode(
          state.replaceAll(
            RegExp(r'function\s*\([^)]*\)\s*\{[\s\S]*?\}'),
            '""',
          ),
        ),
        id,
      );
    } on FormatException {
      invalidPlayback(id);
    }

    return jsonObj;
  }

  @override
  Future<LiveSearchRoomResult> searchRooms(
    String keyword, {
    int page = 1,
  }) async {
    var resultText = await HttpClient.instance.getJson(
      "https://search.cdn.huya.com/",
      queryParameters: {
        "m": "Search",
        "do": "getSearchContent",
        "q": keyword,
        "uid": 0,
        "v": 4,
        "typ": -5,
        "livestate": 0,
        "rows": 20,
        "start": (page - 1) * 20,
      },
    );
    var result = json.decode(resultText);
    var items = <LiveRoomItem>[];
    for (var item in result["response"]["3"]["docs"]) {
      var cover = item["game_screenshot"].toString();
      if (!cover.contains("?")) {
        cover += "?x-oss-process=style/w338_h190&";
      }

      var title = item["game_introduction"]?.toString() ?? "";
      if (title.isEmpty) {
        title = item["game_roomName"]?.toString() ?? "";
      }

      var roomItem = LiveRoomItem(
        roomId: item["room_id"].toString(),
        title: title,
        cover: cover,
        userName: item["game_nick"].toString(),
        online: int.tryParse(item["game_total_count"].toString()) ?? 0,
        liveStatus: item['gameLiveOn'] is bool
            ? item['gameLiveOn'] as bool
            : null,
      );
      items.add(roomItem);
    }
    var hasMore = result["response"]["3"]["numFound"] > (page * 20);
    return LiveSearchRoomResult(hasMore: hasMore, items: items);
  }

  @override
  Future<LiveSearchAnchorResult> searchAnchors(
    String keyword, {
    int page = 1,
  }) async {
    var resultText = await HttpClient.instance.getJson(
      "https://search.cdn.huya.com/",
      queryParameters: {
        "m": "Search",
        "do": "getSearchContent",
        "q": keyword,
        "uid": 0,
        "v": 1,
        "typ": -5,
        "livestate": 0,
        "rows": 20,
        "start": (page - 1) * 20,
      },
    );
    var result = json.decode(resultText);
    var items = <LiveAnchorItem>[];
    for (var item in result["response"]["1"]["docs"]) {
      var anchorItem = LiveAnchorItem(
        roomId: item["room_id"].toString(),
        avatar: item["game_avatarUrl180"].toString(),
        userName: item["game_nick"].toString(),
        liveStatus: item['gameLiveOn'] == true || item['gameLiveOn'] == 1,
        statusKnown: const {true, false, 0, 1}.contains(item['gameLiveOn']),
      );
      items.add(anchorItem);
    }
    var hasMore = result["response"]["1"]["numFound"] > (page * 20);
    return LiveSearchAnchorResult(hasMore: hasMore, items: items);
  }

  @override
  Future<bool> getLiveStatus({required String roomId}) async {
    var roomInfo = await _getRoomInfo(roomId);
    return LiveStatusParser.huya(roomInfo);
  }

  @override
  Future<LiveRoomStatus> getRoomStatusSnapshot({required String roomId}) async {
    final info = await _getRoomInfo(roomId);
    final live = LiveStatusParser.huya(info);
    final current = info['roomInfo']?['tLiveInfo'];
    return LiveRoomStatus(
      live: live,
      showTime: live && current is Map
          ? playbackStartSeconds(current['iStartTime'])
          : null,
    );
  }

  /// 匿名登录获取uid
  Future<String> getAnonymousUid() async {
    var result = await HttpClient.instance.postJson(
      "https://udblgn.huya.com/web/anonymousLogin",
      data: {
        "appId": 5002,
        "byPass": 3,
        "context": "",
        "version": "2.4",
        "data": {}
      },
      header: {
        "user-agent": kUserAgent,
      },
    );
    return result["data"]["uid"].toString();
  }

  int rotl64(int t) {
    final low = t & 0xFFFFFFFF;
    final rotatedLow =
    ((low << 8) | (low >> 24)) & 0xFFFFFFFF;
    final high = t & ~0xFFFFFFFF;
    return high | rotatedLow;
  }

  String getUUid() {
    var currentTime = DateTime.now().millisecondsSinceEpoch;
    var randomValue = Random().nextInt(4294967295);
    var result = (currentTime % 10000000000 * 1000 + randomValue) % 4294967295;
    return result.toString();
  }

  String getUid({int? t, int? e}) {
    var n = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
        .split("");
    var o = List.filled(36, '');
    if (t != null) {
      for (var i = 0; i < t; i++) {
        o[i] = n[Random().nextInt(e ?? n.length)];
      }
    } else {
      o[8] = o[13] = o[18] = o[23] = "-";
      o[14] = "4";
      for (var i = 0; i < 36; i++) {
        if (o[i].isEmpty) {
          var r = Random().nextInt(16);
          o[i] = n[19 == i ? 3 & r | 8 : r];
        }
      }
    }
    return o.join("");
  }

  // String getRealUrl(String e) {
  //   //https://github.com/wbt5/real-url/blob/master/huya.py
  //   //使用ChatGPT转换的Dart代码,ChatGPT真好用
  //   List<String> iAndB = e.split('?');
  //   String i = iAndB[0];
  //   String b = iAndB[1];
  //   List<String> r = i.split('/');
  //   String s = r[r.length - 1].replaceAll(RegExp(r'.(flv|m3u8)'), '');
  //   List<String> bs = b.split('&');
  //   List<String> c = [];
  //   c.addAll(bs.take(3));
  //   c.add(bs.skip(3).join("&"));
  //   Map<String, String> n = {};
  //   for (var str in c) {
  //     List<String> keyValue = str.split('=');
  //     n[keyValue[0]] = keyValue[1];
  //   }
  //   String fm = Uri.decodeFull(n['fm'] ?? "").split("&")[0];
  //   String u = utf8.decode(base64Decode(fm));
  //   String p = u.split('_')[0];
  //   String f = (DateTime.now().millisecondsSinceEpoch * 1000).toString();
  //   String l = n['wsTime'] ?? "";
  //   String t = '0';
  //   String h = [p, t, s, f, l].join("_");
  //   String m = md5.convert(utf8.encode(h)).toString();
  //   String y = c[c.length - 1];
  //   String url = "$i?wsSecret=$m&wsTime=$l&u=$t&seqid=$f&$y";
  //   url = url.replaceAll("&ctype=tars_mobile", "");
  //   url = url.replaceAll(RegExp(r"ratio=\d+&"), "");
  //   url = url.replaceAll(RegExp(r"imgplus_\d+"), "imgplus");
  //   return url;
  // }

  String processAnticode(String anticode, String uid, String streamname) {
    // 来源：https://github.com/iceking2nd/real-url/blob/master/huya.py
    // https://github.com/SeaHOH/ykdl/blob/master/ykdl/extractors/huya/live.py
    // 通过ChatGPT转换的Dart代码
    var query = Uri.splitQueryString(anticode);

    query["t"] = "103";
    query["ctype"] = "tars_mobile";

    final wsTime = (DateTime.now().millisecondsSinceEpoch ~/ 1000 + 21600)
        .toRadixString(16);
    final seqId =
        (DateTime.now().millisecondsSinceEpoch + int.parse(uid)).toString();

    final fm = utf8.decode(base64.decode(Uri.decodeComponent(query['fm']!)));
    final wsSecretPrefix = fm.split('_').first;
    final wsSecretHash = md5
        .convert(utf8.encode('$seqId|${query["ctype"]}|${query["t"]}'))
        .toString();
    final wsSecret = md5
        .convert(utf8.encode(
            '${wsSecretPrefix}_${uid}_${streamname}_${wsSecretHash}_$wsTime'))
        .toString();

    return Uri(queryParameters: {
      "wsSecret": wsSecret,
      "wsTime": wsTime,
      "seqid": seqId,
      "ctype": query["ctype"]!,
      "ver": "1",
      "fs": query["fs"]!,
      // "sphdcdn": query["sphdcdn"] ?? "",
      // "sphdDC": query["sphdDC"] ?? "",
      // "sphd": query["sphd"] ?? "",
      // "exsphd": query["exsphd"] ?? "",
      "dMod": "mseh-0",
      "sdkPcdn": "1_1",
      "uid": uid,
      "uuid": getUUid(),
      "t": query["t"]!,
      "sv": "202411221719",
      "sdk_sid": "1732862566708",
      "a_block": "0"
    }).query;
  }

  @override
  Future<List<LiveSuperChatMessage>> getSuperChatMessage(
      {required String roomId}) {
    //尚不支持
    return Future.value([]);
  }
}

class HuyaUrlDataModel {
  final String url;
  final String uid;
  List<HuyaLineModel> lines;
  List<HuyaBitRateModel> bitRates;

  HuyaUrlDataModel({
    required this.bitRates,
    required this.lines,
    required this.url,
    required this.uid,
  });

  @override
  String toString() {
    return json.encode({
      "url": url,
      "uid": uid,
      "lines": lines.map((e) => e.toString()).toList(),
      "bitRates": bitRates.map((e) => e.toString()).toList(),
    });
  }
}

enum HuyaLineType {
  flv,
  hls,
}

class HuyaLineModel {
  final String line;
  final String cdnType;
  final String flvAntiCode;
  final String hlsAntiCode;
  final String streamName;
  final HuyaLineType lineType;
  int bitRate;
  final int presenterUid; // topSid = subSid = presenterUid

  HuyaLineModel({
    required this.line,
    required this.lineType,
    required this.flvAntiCode,
    required this.hlsAntiCode,
    required this.streamName,
    required this.cdnType,
    this.bitRate = 0,
    required this.presenterUid,
  });

  @override
  String toString() {
    return json.encode({
      "line": line,
      "cdnType": cdnType,
      "flvAntiCode": flvAntiCode,
      "hlsAntiCode": hlsAntiCode,
      "streamName": streamName,
      "lineType": lineType.toString(),
      "presenterUid": presenterUid,
    });
  }
}

class HuyaBitRateModel {
  final String name;
  final int bitRate;

  HuyaBitRateModel({
    required this.bitRate,
    required this.name,
  });

  @override
  String toString() {
    return json.encode({
      "name": name,
      "bitRate": bitRate,
    });
  }
}
