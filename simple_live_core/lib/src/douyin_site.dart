import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_core/src/common/playback_response.dart';
import 'package:simple_live_core/src/common/http_client.dart';
import 'package:simple_live_core/src/common/live_status_parser.dart';
import 'package:simple_live_core/src/scripts/douyin_sign.dart';

typedef DouyinPartitionLoader =
    Future<LiveCategoryResult> Function(
      String partitionId,
      String partitionType, {
      required int count,
      int offset,
    });
typedef DouyinCategoryLoader = Future<List<LiveCategory>> Function();

class _PartitionBatch {
  final List<LiveRoomItem>? items;
  final CoreError? error;
  const _PartitionBatch({this.items, this.error});
}

class DouyinSite extends LiveSite {
  DouyinSite({
    DouyinPartitionLoader? partitionLoader,
    DouyinCategoryLoader? categoryLoader,
  }) : _partitionLoader = partitionLoader,
       _categoryLoader = categoryLoader;

  final DouyinPartitionLoader? _partitionLoader;
  final DouyinCategoryLoader? _categoryLoader;

  static const int kRecommendPageSize = 15;
  static const int kHomeCategoryLimit = 8;
  static const int kHomeCategoryRoomCount = 5;
  static const int kHomeRequestConcurrency = 4;

  final _searchRecovery = PlatformRecovery();
  List<LiveRoomItem>? _recommendSnapshot;
  Future<List<LiveRoomItem>>? _recommendBuild;
  final _broadcastStartTimes = <String, String>{};

  @override
  String id = "douyin";

  @override
  String name = "抖音直播";

  @override
  LiveDanmaku getDanmaku() => DouyinDanmaku(refreshSession: _getChatSession);

  /// 使用 QQBrowser User-Agent（参考 DouyinLiveRecorder）
  static const String kDefaultUserAgent =
      "Mozilla/5.0 (Windows NT 10.0; WOW64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/116.0.5845.97 Safari/537.36 Core/1.116.567.400 QQBrowser/19.7.6764.400";

  static const String kDefaultReferer = "https://live.douyin.com";

  static const String kDefaultAuthority = "live.douyin.com";

  /// Legacy guest-session compatibility value; user credentials always win.
  /// Its continued validity is platform-dependent and must not be assumed.
  static const String kDefaultCookie =
      "ttwid=1%7CB1qls3GdnZhUov9o2NxOMxxYS2ff6OSvEWbv0ytbES4%7C1680522049%7C280d802d6d478e3e78d0c807f7c487e7ffec0ae4e5fdd6a0fe74c3c6af149511";

  /// 用户设置的 cookie
  String _cookie = "";
  String get cookie => _cookie;
  set cookie(String value) {
    if (_cookie == value) return;
    _cookie = value;
    invalidateStatusCache();
  }

  final Map<String, dynamic> headers = const {
    "Authority": kDefaultAuthority,
    "Referer": kDefaultReferer,
    "User-Agent": kDefaultUserAgent,
  };

  Future<Map<String, dynamic>> getRequestHeaders() async => {
    ...headers,
    'cookie': cookie.isNotEmpty ? cookie : kDefaultCookie,
  };

  @override
  Future<List<LiveCategory>> getCategores() async {
    final result = await HttpClient.instance.getText(
      "https://live.douyin.com/",
      queryParameters: {},
      header: await getRequestHeaders(),
    );
    return parseCategories(result);
  }

  static List<LiveCategory> parseCategories(String html) {
    final categories = <LiveCategory>[];
    final data = _extractCategoryData(html);
    for (final raw in data) {
      final item = _searchMap(raw);
      final partition = _searchMap(item?["partition"]);
      if (item == null || partition == null) continue;
      final id =
          "${_searchText(partition["id_str"])},${_searchText(partition["type"])}";
      if (id == ",") continue;

      final subs = <LiveSubCategory>[];
      final subList = item["sub_partition"];
      if (subList is List) {
        for (final subRaw in subList) {
          final subPartition = _searchMap(_searchMap(subRaw)?["partition"]);
          if (subPartition == null) continue;
          subs.add(
            LiveSubCategory(
              id: "${_searchText(subPartition["id_str"])},${_searchText(subPartition["type"])}",
              name: _searchText(subPartition["title"]),
              parentId: id,
              pic: "",
            ),
          );
        }
      }

      final category = LiveCategory(
        children: subs,
        id: id,
        name: _searchText(partition["title"]),
      );
      subs.insert(
        0,
        LiveSubCategory(
          id: category.id,
          name: category.name,
          parentId: category.id,
          pic: "",
        ),
      );
      categories.add(category);
    }
    return categories;
  }

  @override
  Future<LiveCategoryResult> getCategoryRooms(
    LiveSubCategory category, {
    int page = 1,
  }) async {
    final ids = category.id.split(',');
    if (ids.length < 2) throw _invalidSearchResponse();
    final result = await _loadPartition(
      ids[0],
      ids[1],
      count: kRecommendPageSize,
      offset: (page - 1) * kRecommendPageSize,
    );
    return LiveCategoryResult(hasMore: result.hasMore, items: result.items);
  }

  @override
  Future<LiveCategoryResult> getRecommendRooms({int page = 1}) async {
    final requestedPage = page < 1 ? 1 : page;
    if (requestedPage == 1) {
      _recommendSnapshot = null;
    }

    var all = _recommendSnapshot;
    if (all == null) {
      final build = _recommendBuild ??= _buildRecommendSnapshot();
      try {
        all = await build;
        if (identical(_recommendBuild, build)) {
          _recommendSnapshot = all;
          _recommendBuild = null;
        }
      } catch (error) {
        if (identical(_recommendBuild, build)) _recommendBuild = null;
        rethrow;
      }
    }

    final start = (requestedPage - 1) * kRecommendPageSize;
    if (start >= all.length) {
      return LiveCategoryResult(hasMore: false, items: <LiveRoomItem>[]);
    }
    final end = min(start + kRecommendPageSize, all.length);
    return LiveCategoryResult(
      hasMore: end < all.length,
      items: all.sublist(start, end),
    );
  }

  Future<List<LiveRoomItem>> _buildRecommendSnapshot() async {
    final categories = <LiveCategory>[];
    CoreError? categoryError;
    try {
      final loaded = await (_categoryLoader?.call() ?? getCategores());
      categories.addAll(loaded.take(kHomeCategoryLimit));
    } on CoreError catch (error) {
      if (error.kind == CoreErrorKind.cancelled) rethrow;
      categoryError = error;
    } catch (error) {
      categoryError = CoreError(
        '抖音热门分区读取失败',
        site: 'douyin',
        kind: CoreErrorKind.schemaChanged,
      );
      CoreLog.error(error);
    }

    final requests = <Future<_PartitionBatch> Function()>[
      () => _loadPartitionBatch('720', '1', kRecommendPageSize),
      for (final category in categories)
        () {
          final ids = category.id.split(',');
          if (ids.length < 2) {
            return Future.value(
              _PartitionBatch(
                error: CoreError(
                  '抖音热门分区响应异常',
                  site: 'douyin',
                  kind: CoreErrorKind.schemaChanged,
                ),
              ),
            );
          }
          return _loadPartitionBatch(ids[0], ids[1], kHomeCategoryRoomCount);
        },
    ];

    final outcomes = await _runPartitionBatches(
      requests,
      kHomeRequestConcurrency,
    );
    final batches = <List<LiveRoomItem>>[];
    final failures = <CoreError>[];
    for (final outcome in outcomes) {
      final items = outcome.items;
      if (items != null) batches.add(items);
      final error = outcome.error;
      if (error != null) {
        if (error.kind == CoreErrorKind.cancelled) throw error;
        failures.add(error);
      }
    }
    if (batches.isEmpty) throw _recommendFailure(failures, categoryError);
    return _mergeRooms(batches);
  }

  Future<_PartitionBatch> _loadPartitionBatch(
    String partitionId,
    String partitionType,
    int count,
  ) async {
    try {
      final result = await _loadPartition(
        partitionId,
        partitionType,
        count: count,
      );
      return _PartitionBatch(items: result.items);
    } on CoreError catch (error) {
      return _PartitionBatch(error: error);
    } catch (error) {
      CoreLog.error(error);
      return _PartitionBatch(
        error: CoreError(
          '抖音热门分区响应异常',
          site: 'douyin',
          kind: CoreErrorKind.schemaChanged,
        ),
      );
    }
  }

  Future<List<_PartitionBatch>> _runPartitionBatches(
    List<Future<_PartitionBatch> Function()> tasks,
    int limit,
  ) async {
    final outcomes = List<_PartitionBatch?>.filled(tasks.length, null);
    var next = 0;
    Future<void> worker() async {
      while (true) {
        final index = next++;
        if (index >= tasks.length) return;
        try {
          outcomes[index] = await tasks[index]();
        } catch (error) {
          outcomes[index] = _PartitionBatch(
            error: error is CoreError
                ? error
                : CoreError(
                    '抖音热门分区响应异常',
                    site: 'douyin',
                    kind: CoreErrorKind.schemaChanged,
                  ),
          );
        }
      }
    }

    await Future.wait(List.generate(min(limit, tasks.length), (_) => worker()));
    return [for (final outcome in outcomes) outcome!];
  }

  CoreError _recommendFailure(
    List<CoreError> failures,
    CoreError? categoryError,
  ) {
    final all = <CoreError>[
      ...failures,
      if (categoryError != null) categoryError,
    ];
    final rateLimited =
        all.isNotEmpty &&
        all.every((error) => error.kind == CoreErrorKind.rateLimited);
    final authRequired = all.any(
      (error) => error.kind == CoreErrorKind.authRequired,
    );
    var retryAfter = failures.isEmpty ? null : failures.first.retryAfter;
    return CoreError(
      '抖音热门直播加载失败',
      site: 'douyin',
      kind: rateLimited
          ? CoreErrorKind.rateLimited
          : authRequired
          ? CoreErrorKind.authRequired
          : CoreErrorKind.transport,
      failures: all,
      retryAfter: retryAfter,
    );
  }

  Future<LiveCategoryResult> _loadPartition(
    String partitionId,
    String partitionType, {
    required int count,
    int offset = 0,
  }) {
    final loader = _partitionLoader;
    if (loader != null) {
      return loader(partitionId, partitionType, count: count, offset: offset);
    }
    return _fetchPartitionRooms(
      partitionId,
      partitionType,
      count: count,
      offset: offset,
    );
  }

  Future<LiveCategoryResult> _fetchPartitionRooms(
    String partitionId,
    String partitionType, {
    required int count,
    int offset = 0,
  }) async {
    String serverUrl =
        "https://live.douyin.com/webcast/web/partition/detail/room/v2/";
    var uri = Uri.parse(serverUrl).replace(
      scheme: "https",
      port: 443,
      queryParameters: {
        "aid": '6383',
        "app_name": "douyin_web",
        "live_id": '1',
        "device_platform": "web",
        "language": "zh-CN",
        "enter_from": "link_share",
        "cookie_enabled": "true",
        "screen_width": "1980",
        "screen_height": "1080",
        "browser_language": "zh-CN",
        "browser_platform": "Win32",
        "browser_name": "Edge",
        "browser_version": "125.0.0.0",
        "browser_online": "true",
        "count": count.toString(),
        "offset": offset.toString(),
        "partition": partitionId,
        "partition_type": partitionType,
        "req_from": '2',
      },
    );
    var requestUrl = DouyinSign.getAbogusUrl(uri.toString(), kDefaultUserAgent);

    var response = await HttpClient.instance.getJson(
      requestUrl,
      header: await getRequestHeaders(),
    );
    return parsePartitionRooms(response, count: count);
  }

  static LiveCategoryResult parsePartitionRooms(
    Object? response, {
    required int count,
  }) {
    final data = _searchMap(response)?["data"];
    final list = _searchMap(data)?["data"];
    if (list is! List) throw _invalidSearchResponse();

    final items = <LiveRoomItem>[];
    for (final raw in list) {
      final item = _searchMap(raw);
      final room = _searchMap(item?["room"]);
      if (item == null || room == null) continue;
      final owner = _searchMap(room["owner"]);
      final id = _stableSearchRoomId(item["web_rid"] ?? owner?["web_rid"]);
      if (id.isEmpty) continue;
      final online = _roomOnline(room);
      items.add(
        LiveRoomItem(
          roomId: id,
          title: _searchText(room["title"]),
          cover: _searchImage(room["cover"]),
          userName: _searchText(owner?["nickname"]),
          online: online.value,
          onlineKnown: online.known,
        ),
      );
    }
    return LiveCategoryResult(hasMore: list.length >= count, items: items);
  }

  static List<LiveRoomItem> _mergeRooms(Iterable<List<LiveRoomItem>> batches) {
    final order = <String>[];
    final merged = <String, LiveRoomItem>{};
    for (final batch in batches) {
      for (final item in batch) {
        if (item.roomId.isEmpty) continue;
        final existing = merged[item.roomId];
        if (existing == null) {
          order.add(item.roomId);
          merged[item.roomId] = item;
          continue;
        }
        merged[item.roomId] = LiveRoomItem(
          roomId: existing.roomId,
          title: existing.title.isNotEmpty ? existing.title : item.title,
          cover: existing.cover.isNotEmpty ? existing.cover : item.cover,
          userName: existing.userName.isNotEmpty
              ? existing.userName
              : item.userName,
          online: existing.onlineKnown ? existing.online : item.online,
          onlineKnown: existing.onlineKnown || item.onlineKnown,
          liveStatus: existing.liveStatus ?? item.liveStatus,
          profile: existing.profile ?? item.profile,
          accountId: existing.accountId ?? item.accountId,
        );
      }
    }

    final entries = <(int, LiveRoomItem)>[
      for (var index = 0; index < order.length; index++)
        (index, merged[order[index]]!),
    ];
    entries.sort((a, b) {
      final aKnown = a.$2.onlineKnown;
      final bKnown = b.$2.onlineKnown;
      if (aKnown != bKnown) return aKnown ? -1 : 1;
      if (aKnown) {
        final byOnline = b.$2.online.compareTo(a.$2.online);
        if (byOnline != 0) return byOnline;
      }
      return a.$1.compareTo(b.$1);
    });
    return [for (final entry in entries) entry.$2];
  }

  static ({int value, bool known}) _roomOnline(Map room) {
    final stats = _searchMap(room['room_view_stats']);
    final roomStats = _searchMap(room['stats']);
    final label = _searchText(stats?['display_long']);
    final displayShowsOnline = label.contains('在线') && !label.contains('累计');
    final online =
        _parseOnline(room['user_count']) ??
        _parseOnline(roomStats?['user_count']) ??
        _parseOnline(room['user_count_str']) ??
        (displayShowsOnline
            ? _parseOnline(stats?['display_value']) ??
                  _parseOnline(stats?['display_short'])
            : null);
    return (value: online ?? 0, known: online != null);
  }

  static int? _parseOnline(Object? value) {
    if (value is int) return value < 0 ? null : value;
    if (value is num) {
      if (!value.isFinite || value < 0) return null;
      final parsed = value.toInt();
      return parsed;
    }
    final text = _searchText(value).replaceAll(',', '').replaceAll('+', '');
    if (text.isEmpty) return null;
    final direct = int.tryParse(text);
    if (direct != null) return direct < 0 ? null : direct;
    final match = RegExp(r'^([0-9]+(?:\.[0-9]+)?)(万|亿)?$').firstMatch(text);
    if (match == null) return null;
    final base = double.tryParse(match.group(1)!);
    if (base == null) return null;
    final unit = switch (match.group(2)) {
      '万' => 10000.0,
      '亿' => 100000000.0,
      _ => 1.0,
    };
    final scaled = base * unit;
    return scaled.isFinite ? scaled.round() : null;
  }

  @override
  Future<LiveRoomDetail> getPlaybackDetail({required String roomId}) =>
      roomId.length <= 16
      ? getRoomDetailByWebRid(roomId, playback: true)
      : getRoomDetailByRoomId(roomId, playback: true);

  @override
  Future<LiveRoomDetail> getRoomDetail({required String roomId}) =>
      roomId.length <= 16
      ? getRoomDetailByWebRid(roomId)
      : getRoomDetailByRoomId(roomId);

  Future<LiveRoomDetail> getRoomDetailByRoomId(
    String roomId, {
    bool playback = false,
  }) async {
    final response = await _getRoomDataByRoomId(roomId);
    final room = playbackMap(playbackMap(response['data'], id)['room'], id);
    final webRid = _stableSearchRoomId(_searchMap(room['owner'])?['web_rid']);
    // A broadcast ID expires on restart. Resolve the anchor's stable ID.
    if (LiveStatusParser.douyinStatusCode(room) == 4 && webRid.isNotEmpty) {
      return getRoomDetailByWebRid(webRid, playback: playback);
    }
    return _detail(
      room,
      webRid.isEmpty ? roomId : webRid,
      broadcast: roomId,
      playback: playback,
    );
  }

  Future<LiveRoomDetail> getRoomDetailByWebRid(
    String webRid, {
    bool playback = false,
  }) async {
    try {
      return await _getRoomDetailByWebRidApi(webRid, playback);
    } catch (error) {
      _checkFallback(error);
      return _getRoomDetailByWebRidHtml(webRid, playback);
    }
  }

  static void _checkFallback(Object error) {
    RequestContext.current?.check();
    if (error is CoreError &&
        (error.kind == CoreErrorKind.rateLimited ||
            error.kind == CoreErrorKind.authRequired ||
            error.kind == CoreErrorKind.cancelled)) {
      throw error;
    }
  }

  Future<LiveRoomDetail> _getRoomDetailByWebRidApi(
    String webRid,
    bool playback,
  ) async {
    final data = await _getRoomDataByApi(webRid);
    final rooms = data['data'];
    final account = _searchMap(data['user']);
    if (rooms is List &&
        rooms.isEmpty &&
        _searchLiveStatus(account?['live_status']) == false) {
      return _detail(
        const {'status': 4},
        webRid,
        account: account,
        playback: playback,
      );
    }
    if (rooms is! List || rooms.isEmpty) invalidPlayback(id);
    return _detail(
      playbackMap(rooms.first, id),
      webRid,
      account: account,
      playback: playback,
    );
  }

  Future<LiveRoomDetail> _getRoomDetailByWebRidHtml(
    String webRid,
    bool playback,
  ) async {
    final (data, sessionCookie) = await _getRoomDataByHtml(webRid);
    final info = playbackMap(_searchMap(data['roomStore'])?['roomInfo'], id);
    return _detail(
      playbackMap(info['room'], id),
      webRid,
      account: _searchMap(info['anchor']),
      playback: playback,
      page: data,
      sessionCookie: sessionCookie,
    );
  }

  // All three endpoints can omit optional metadata. A missing cover, avatar
  // or chat ID must not prevent an otherwise valid stream from opening.
  Future<LiveRoomDetail> _detail(
    Map room,
    String webRid, {
    String? broadcast,
    Map? account,
    required bool playback,
    Map? page,
    String sessionCookie = '',
  }) async {
    final live = LiveStatusParser.douyinStatusCode(room) == 2;
    final owner = _searchMap(room['owner']);
    final primary = live ? owner : account;
    final secondary = live ? account : owner;
    String field(String name) {
      final value = _searchText(primary?[name]);
      return value.isNotEmpty ? value : _searchText(secondary?[name]);
    }

    final avatar = _searchImage(primary?['avatar_thumb']);
    final roomId = broadcast ?? _searchText(room['id_str'] ?? room['id']);
    // Use the current HTML session when available. Otherwise the chat
    // connection obtains its own session without delaying video startup.
    final chat = !live || roomId.isEmpty
        ? null
        : page != null || playback
        ? _chatArgs(webRid, roomId, page ?? const {}, sessionCookie)
        : await _getChatSession(webRid, roomId);
    final showTime = !live
        ? null
        : playback || broadcast != null
        ? _startTime(room)
        : await _resolveStartTime(room, roomId);
    return LiveRoomDetail(
      roomId: webRid,
      title: _searchText(room['title']),
      cover: live ? _searchImage(room['cover']) : '',
      userName: field('nickname'),
      userAvatar: avatar.isEmpty
          ? _searchImage(secondary?['avatar_thumb'])
          : avatar,
      online: live ? _roomOnline(room).value : 0,
      status: live,
      showTime: showTime,
      url: 'https://live.douyin.com/$webRid',
      introduction: field('signature'),
      notice: '',
      danmakuData: chat,
      data: live ? room['stream_url'] : const {},
    );
  }

  static String? _startTime(Object? room) => room is! Map
      ? null
      : playbackStartSeconds(room['start_time']) ??
            playbackStartSeconds(room['live_start_time']);

  @override
  Future<String?> resolveLiveStartTime(LiveRoomDetail detail) async {
    if (!detail.status || detail.showTime != null) return detail.showTime;
    final args = detail.danmakuData;
    if (args is! DouyinDanmakuArgs ||
        !RegExp(r'^\d{17,20}$').hasMatch(args.roomId)) {
      return null;
    }
    // A web RID is permanent, whereas a reflow room ID belongs to one
    // broadcast. Do not follow redirects to a more recent broadcast here.
    final data = await _getRoomDataByRoomId(args.roomId);
    final room = _searchMap(_searchMap(data['data'])?['room']);
    if (room == null || LiveStatusParser.douyinStatusCode(room) != 2) {
      return null;
    }
    final broadcast = _searchText(room['id_str'] ?? room['id']);
    if (broadcast.isNotEmpty && broadcast != args.roomId) return null;
    return _startTime(room);
  }

  Future<String?> _resolveStartTime(Map room, String roomId) async {
    final startTime = _startTime(room);
    if (startTime != null || !RegExp(r'^\d{17,20}$').hasMatch(roomId)) {
      return startTime;
    }
    final cached = _broadcastStartTimes[roomId];
    if (cached != null) return cached;
    // Reflow gives the start time for the exact broadcast, which is often
    // absent from web room metadata.
    final parent = RequestContext.current;
    final context = RequestContext.child(timeout: const Duration(seconds: 4));
    try {
      final data = await context.run(() => _getRoomDataByRoomId(roomId));
      final resolved = _startTime(_searchMap(data['data'])?['room']);
      if (resolved != null) {
        if (_broadcastStartTimes.length >= 128) {
          _broadcastStartTimes.remove(_broadcastStartTimes.keys.first);
        }
        _broadcastStartTimes[roomId] = resolved;
      }
      return resolved;
    } catch (_) {
      parent?.check();
      return null;
    }
  }

  Future<DouyinDanmakuArgs> _getChatSession(
    String webRid,
    String roomId,
  ) async {
    final parent = RequestContext.current;
    final context = RequestContext.child(timeout: const Duration(seconds: 4));
    try {
      final (html, sessionCookie) = await context.run(
        () => _getRoomPage(webRid),
      );
      return _chatArgs(
        webRid,
        roomId,
        _parseRoomState(html) ?? const {},
        sessionCookie,
      );
    } catch (_) {
      parent?.check();
      return _chatArgs(webRid, roomId, const {}, '');
    }
  }

  DouyinDanmakuArgs _chatArgs(
    String webRid,
    String roomId,
    Map state,
    String sessionCookie,
  ) {
    final roomStore = _searchMap(state['roomStore']);
    final room = _searchMap(_searchMap(roomStore?['roomInfo'])?['room']);
    final pageRoomId = _searchText(room?['id_str'] ?? room?['id']);
    final user = _searchMap(state['userStore']);
    final visitor = _searchText(_searchMap(user?['odin'])?['user_unique_id']);
    final matchingSession =
        roomId.isNotEmpty &&
        pageRoomId == roomId &&
        RegExp(r'^\d{17,20}$').hasMatch(visitor) &&
        sessionCookie.isNotEmpty;
    return DouyinDanmakuArgs(
      webRid: webRid,
      roomId: roomId,
      userId: matchingSession ? visitor : '',
      cookie: matchingSession ? sessionCookie : '',
    );
  }

  Future<(String, String)> _getRoomPage(String webRid) async {
    final supplied = cookie;
    final response = await HttpClient.instance.getTextResponse(
      'https://live.douyin.com/$webRid',
      header: {...headers, if (supplied.isNotEmpty) 'Cookie': supplied},
    );
    final session = <String, String>{};
    void addCookie(String pair) {
      final separator = pair.indexOf('=');
      if (separator <= 0) return;
      session[pair.substring(0, separator).trim()] = pair;
    }

    for (final pair in supplied.split(';')) {
      addCookie(pair.trim());
    }
    // A browser uses the new visitor cookies returned with this page. The
    // account's login cookies continue to come from the configured session.
    for (final line in response.headers['set-cookie'] ?? const <String>[]) {
      final pair = line.split(';').first.trim();
      if (RegExp(
        r'^(ttwid|__ac_nonce|__ac_signature|msToken|UIFID_TEMP)=',
      ).hasMatch(pair)) {
        addCookie(pair);
      }
    }
    return (response.data ?? '', session.values.join('; '));
  }

  Future<String> _getWebCookie(String webRid) async =>
      (await _getRoomPage(webRid)).$2;

  /// 通过webRid获取直播间Web信息
  /// - [webRid] 直播间RID
  Future<(Map, String)> _getRoomDataByHtml(String webRid) async {
    final (html, sessionCookie) = await _getRoomPage(webRid);
    final state = _parseRoomState(html);
    if (state == null) throw const FormatException('抖音页面缺少房间状态');
    return (state, sessionCookie);
  }

  static Map? _parseRoomState(String html) {
    final renderData = RegExp(
      r'(\{\\"state\\":\{\\"appStore.*?)\]\\n',
    ).firstMatch(html)?.group(1);
    if (renderData == null) return null;
    try {
      final data = _searchMap(json.decode(json.decode('"$renderData"')));
      return _searchMap(data?['state']);
    } on FormatException {
      return null;
    }
  }

  /// 通过webRid获取直播间Web信息
  /// - [webRid] 直播间RID
  Future<Map> _getRoomDataByApi(String webRid) async {
    String serverUrl = "https://live.douyin.com/webcast/room/web/enter/";

    // 提前获取 headers
    var requestHeader = await getRequestHeaders();

    // 使用动态 Referer（包含房间号，参考 DouyinLiveRecorder）
    requestHeader["Referer"] = "https://live.douyin.com/$webRid";

    var uri = Uri.parse(serverUrl).replace(
      scheme: "https",
      port: 443,
      queryParameters: {
        "aid": '6383',
        "app_name": "douyin_web",
        "live_id": '1',
        "device_platform": "web",
        "language": "zh-CN",
        "browser_language": "zh-CN",
        "browser_platform": "Win32",
        "browser_name": "Chrome",
        "browser_version": "125.0.0.0",
        "web_rid": webRid,
        "msToken": "",
      },
    );
    var requestUrl = DouyinSign.getAbogusUrl(uri.toString(), kDefaultUserAgent);

    var result = await HttpClient.instance.getJson(
      requestUrl,
      header: requestHeader,
    );

    return playbackMap(playbackMap(result, id)['data'], id);
  }

  /// 通过roomId获取直播间信息
  /// - [roomId] 直播间ID
  Future<Map> _getRoomDataByRoomId(String roomId) async {
    var result = await HttpClient.instance.getJson(
      'https://webcast.amemv.com/webcast/room/reflow/info/',
      queryParameters: {
        "type_id": 0,
        "live_id": 1,
        "room_id": roomId,
        "sec_user_id": "",
        "version_code": "99.99.99",
        "app_id": 6383,
      },
      header: await getRequestHeaders(),
    );
    return result;
  }

  @override
  Future<List<LivePlayQuality>> getPlayQualites({
    required LiveRoomDetail detail,
  }) async {
    final data = playbackMap(detail.data, id);
    final sdk = _searchMap(data['live_core_sdk_data']);
    final pull = _searchMap(sdk?['pull_data']);
    final options = _searchMap(pull?['options'])?['qualities'];
    Object? raw = pull?['stream_data'];
    if (raw is String && raw.trimLeft().startsWith('{')) {
      try {
        raw = jsonDecode(raw);
      } on FormatException {
        // Older FLV and HLS maps can still contain valid streams.
        raw = null;
      }
    }
    final streams = _searchMap(_searchMap(raw)?['data']) ?? const {};
    final flv = _searchMap(data['flv_pull_url']) ?? const {};
    final hls = _searchMap(data['hls_pull_url_map']) ?? const {};
    final qualities = <LivePlayQuality>[];
    final seen = <String>{};

    void addQuality(
      String key,
      String label,
      int level, {
      bool positional = false,
    }) {
      if (seen.contains(key)) return;
      final urls = <String>{};
      void add(Object? value) {
        final url = validPlaybackUrl(value);
        if (url != null) urls.add(url);
      }

      final stream = _searchMap(streams[key]);
      for (final kind in ['main', 'backup']) {
        final group = _searchMap(stream?[kind]);
        add(group?['flv']);
        add(group?['hls']);
      }
      for (final legacy in [flv, hls]) {
        if (legacy.containsKey(key)) {
          add(legacy[key]);
        } else if (positional && level > 0 && level <= legacy.length) {
          // Legacy responses may use a different key namespace.
          add(legacy.values.elementAt(legacy.length - level));
        }
      }
      if (urls.isEmpty) return;
      seen.add(key);
      qualities.add(
        LivePlayQuality(
          id: key.isEmpty ? null : key,
          quality: label.isNotEmpty ? label : key,
          sort: level,
          data: urls.toList(),
        ),
      );
    }

    if (options is List) {
      final keys = options
          .whereType<Map>()
          .map((option) => _searchText(option['sdk_key']))
          .toSet();
      final positional = !keys.any(
        (key) =>
            streams.containsKey(key) ||
            flv.containsKey(key) ||
            hls.containsKey(key),
      );
      for (final option in options.whereType<Map>()) {
        final key = _searchText(option['sdk_key']);
        final level = int.tryParse(_searchText(option['level'])) ?? 0;
        addQuality(
          key,
          _searchText(option['name']),
          level,
          positional: positional,
        );
      }
    }
    if (qualities.isEmpty) {
      final keys = {
        ...streams.keys,
        ...flv.keys,
        ...hls.keys,
      }.whereType<String>();
      for (final key in keys) {
        if (key.isNotEmpty) addQuality(key, key, 0);
      }
      final single = validPlaybackUrl(data['hls_pull_url']);
      if (qualities.isEmpty && single != null) {
        qualities.add(
          LivePlayQuality(id: 'hls', quality: '默认', data: [single]),
        );
      }
    } else {
      qualities.sort((a, b) => b.sort.compareTo(a.sort));
    }
    if (qualities.isEmpty) {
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
    final urls = playbackList(
      quality.data,
      id,
    ).map(validPlaybackUrl).whereType<String>().toSet().toList();
    if (urls.isEmpty) invalidPlayback(id);
    return LivePlayUrl(urls: urls);
  }

  @override
  Future<LiveSearchRoomResult> searchRooms(
    String keyword, {
    int page = 1,
  }) async {
    final id = directSearchRoomId(keyword);
    if (id != null) {
      if (page != 1) return LiveSearchRoomResult(hasMore: false, items: []);
      final detail = await getRoomDetail(roomId: id);
      return LiveSearchRoomResult(
        hasMore: false,
        items: [
          LiveRoomItem(
            roomId: id,
            title: detail.title,
            cover: detail.cover,
            userName: detail.userName,
            liveStatus: detail.status,
          ),
        ],
      );
    }

    // Merge the two sources, retaining usable results if one is unavailable.
    final (live, users) = await (
      _searchSource(
        () => _runSearchSource('live', () => _searchLiveRooms(keyword, page)),
      ),
      _searchSource(() => searchAnchors(keyword, page: page)),
    ).wait;
    RequestContext.current?.check();
    if (live.$1 == null && users.$1 == null) throw users.$2!;
    return LiveSearchRoomResult(
      items: _mergeSearchRooms(live.$1?.items ?? [], users.$1?.items ?? []),
      hasMore: live.$1?.hasMore == true || users.$1?.hasMore == true,
      partialFailure: users.$2 ?? live.$2,
    );
  }

  DouyinRoomSearch createRoomSearch(String keyword) =>
      DouyinRoomSearch._(this, keyword);

  static List<LiveRoomItem> _mergeSearchRooms(
    List<LiveRoomItem> rooms,
    List<LiveAnchorItem> anchors,
  ) {
    final items = <LiveRoomItem>[...rooms];
    final byRoom = {for (final item in items) item.roomId: item};
    for (final user in anchors) {
      if (user.roomId.isNotEmpty && byRoom.containsKey(user.roomId)) {
        final previous = byRoom[user.roomId]!;
        items[items.indexOf(previous)] = LiveRoomItem(
          roomId: previous.roomId,
          title: previous.title,
          cover: previous.cover,
          userName: previous.userName,
          online: previous.online,
          onlineKnown: previous.onlineKnown,
          liveStatus:
              previous.liveStatus ??
              (user.statusKnown ? user.liveStatus : null),
          profile: user.profile,
          accountId: user.accountId,
        );
        continue;
      }
      items.add(
        LiveRoomItem(
          roomId: user.roomId,
          title: user.roomTitle ?? '',
          cover: user.avatar,
          userName: user.userName,
          onlineKnown: false,
          liveStatus: user.statusKnown ? user.liveStatus : null,
          profile: user.profile,
          accountId: user.accountId,
        ),
      );
    }
    return items;
  }

  Future<T> _runSearchSource<T>(
    String source,
    Future<T> Function() request,
  ) async {
    final version = statusConfigurationVersion;
    final blocked = _searchRecovery.blocked(source, version);
    if (blocked != null) throw CoreError('抖音搜索暂不可用', site: id, kind: blocked);
    try {
      final result = await request();
      RequestContext.current?.check();
      if (version != statusConfigurationVersion) {
        throw CoreError('抖音搜索账号已变更', kind: CoreErrorKind.cancelled);
      }
      if (_searchRecovery.blocked(source, version) == null) {
        _searchRecovery.succeeded(source);
      }
      return result;
    } catch (error) {
      RequestContext.current?.check();
      if (version == statusConfigurationVersion) {
        _searchRecovery.failed(source, version, error);
      }
      rethrow;
    }
  }

  static Uri webSearchUri(String keyword, {required bool anchors}) => Uri(
    scheme: 'https',
    host: 'www.douyin.com',
    pathSegments: ['search', keyword.trim()],
    queryParameters: {'type': anchors ? 'user' : 'live'},
  );

  static String? directSearchRoomId(String input) {
    final uri = Uri.tryParse(input.trim());
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host != 'live.douyin.com' ||
        uri.port != 443 ||
        uri.userInfo.isNotEmpty ||
        uri.pathSegments.length != 1) {
      return null;
    }
    final id = _stableSearchRoomId(uri.pathSegments.single);
    return id.isEmpty ? null : id;
  }

  Future<(T?, CoreError?)> _searchSource<T>(Future<T> Function() load) async {
    try {
      return (await load(), null);
    } on CoreError catch (error) {
      if (error.kind == CoreErrorKind.cancelled) rethrow;
      return (null, error);
    } on FormatException {
      return (null, _invalidSearchResponse());
    }
  }

  Future<LiveSearchRoomResult> _searchLiveRooms(
    String keyword,
    int page,
  ) async {
    String serverUrl = "https://www.douyin.com/aweme/v1/web/live/search/";
    var uri = Uri.parse(serverUrl).replace(
      scheme: "https",
      port: 443,
      queryParameters: {
        "device_platform": "webapp",
        "aid": "6383",
        "channel": "channel_pc_web",
        "search_channel": "aweme_live",
        "keyword": keyword,
        "search_source": "switch_tab",
        "query_correct_type": "1",
        "is_filter_search": "0",
        "from_group_id": "",
        "offset": ((page - 1) * 10).toString(),
        "count": "10",
        "pc_client_type": "1",
        "version_code": "170400",
        "version_name": "17.4.0",
        "cookie_enabled": "true",
        "screen_width": "1980",
        "screen_height": "1080",
        "browser_language": "zh-CN",
        "browser_platform": "Win32",
        "browser_name": "Edge",
        "browser_version": "125.0.0.0",
        "browser_online": "true",
        "engine_name": "Blink",
        "engine_version": "125.0.0.0",
        "os_name": "Windows",
        "os_version": "10",
        "cpu_core_num": "12",
        "device_memory": "8",
        "platform": "PC",
        "downlink": "10",
        "effective_type": "4g",
        "round_trip_time": "100",
        "webid": "7382872326016435738",
      },
    );
    final result = await _searchResponse(uri, keyword, 'live', 'data');
    final items = <LiveRoomItem>[];
    final seen = <String>{};
    for (final item in result['data'] as List) {
      final raw = _searchMap(_searchMap(item)?['lives'])?['rawdata'];
      if (raw is! String || raw.isEmpty) continue;
      Map? room;
      try {
        room = _searchMap(jsonDecode(raw));
      } on FormatException {
        continue;
      }
      final owner = _searchMap(room?['owner']);
      final id = _stableSearchRoomId(owner?['web_rid']);
      if (id.isEmpty || room == null || owner == null || !seen.add(id))
        continue;
      final online = _roomOnline(room);
      items.add(
        LiveRoomItem(
          roomId: id,
          title: _searchText(room['title']),
          cover: _searchImage(room['cover']),
          userName: _searchText(owner['nickname']),
          profile: _searchProfile(owner),
          accountId: _searchText(owner['unique_id']),
          online: online.value,
          onlineKnown: online.known,
          liveStatus: _searchLiveStatus(room['status']),
        ),
      );
    }
    if (items.isEmpty && (result['data'] as List).isNotEmpty) {
      throw _invalidSearchResponse();
    }
    return LiveSearchRoomResult(
      hasMore: _searchMore(result, result['data'] as List),
      items: items,
    );
  }

  @override
  Future<LiveSearchAnchorResult> searchAnchors(
    String keyword, {
    int page = 1,
  }) => _runSearchSource('user', () => _searchAnchors(keyword, page));

  Future<LiveSearchAnchorResult> _searchAnchors(
    String keyword,
    int page,
  ) async {
    final uri = Uri.https('www.douyin.com', '/aweme/v1/web/discover/search/', {
      'device_platform': 'webapp',
      'aid': '6383',
      'channel': 'channel_pc_web',
      'search_channel': 'aweme_user',
      'keyword': keyword.trim().replaceFirst(RegExp(r'^@'), ''),
      'search_source': 'switch_tab',
      'offset': ((page - 1) * 10).toString(),
      'count': '10',
    });
    final result = await _searchResponse(uri, keyword, 'user', 'user_list');
    return parseUserSearch(result);
  }

  static LiveSearchAnchorResult parseUserSearch(Map result) {
    final data = result['user_list'];
    if (data is! List) throw _invalidSearchResponse();
    final items = <LiveAnchorItem>[];
    final seen = <String>{};
    for (final raw in data) {
      final entry = _searchMap(raw);
      final user = _searchMap(entry?['user_info']);
      if (user == null) continue;
      final profile = _searchProfile(user);
      final room =
          _searchMap(entry?['room_data']) ?? _searchMap(user['room_data']);
      final id = _stableSearchRoomId(user['web_rid'] ?? room?['web_rid']);
      final name = _searchText(user['nickname']);
      if (name.isEmpty || (id.isEmpty && profile == null)) continue;
      if (!seen.add(id.isEmpty ? profile!.path : id)) continue;
      final status = _searchLiveStatus(room?['status'] ?? user['live_status']);
      items.add(
        LiveAnchorItem(
          roomId: id,
          profile: profile,
          accountId: _searchText(user['unique_id']).isEmpty
              ? _searchText(user['short_id'])
              : _searchText(user['unique_id']),
          avatar: _searchImage(user['avatar_thumb']),
          userName: name,
          roomTitle: _searchText(room?['title']),
          liveStatus: status == true,
          statusKnown: status != null,
        ),
      );
    }
    if (items.isEmpty && data.isNotEmpty) throw _invalidSearchResponse();
    return LiveSearchAnchorResult(
      hasMore: _searchMore(result, data),
      items: items,
    );
  }

  Future<Map> _searchResponse(
    Uri uri,
    String keyword,
    String type,
    String field,
  ) async {
    final session = cookie;
    final searchCookie = session.isNotEmpty
        ? session
        : type == 'live'
        ? await _getWebCookie('')
        : '';
    final result = await HttpClient.instance.getJson(
      uri.toString(),
      header: {
        'accept': 'application/json',
        'referer': Uri.https('www.douyin.com', '/search/$keyword', {
          'type': type,
        }).toString(),
        'user-agent': kDefaultUserAgent,
        if (searchCookie.isNotEmpty) 'cookie': searchCookie,
      },
    );
    if (result == null || result == '' || result == 'blocked') {
      throw CoreError(
        '抖音搜索访问受限，请稍后重试',
        site: 'douyin',
        kind: CoreErrorKind.rateLimited,
      );
    }
    if (result is! Map) throw _invalidSearchResponse();
    final statusCode = _searchText(result['status_code']);
    if (statusCode.isNotEmpty && statusCode != '0') {
      final statusMessage = _searchText(result['status_msg']).toLowerCase();
      final loginRequired =
          statusCode == '2483' ||
          statusMessage.contains('登录') ||
          statusMessage.contains('login');
      final rateLimited =
          statusMessage.contains('频繁') ||
          statusMessage.contains('限流') ||
          statusMessage.contains('稍后') ||
          statusMessage.contains('too many');
      final kind = loginRequired
          ? CoreErrorKind.authRequired
          : rateLimited
          ? CoreErrorKind.rateLimited
          : CoreErrorKind.unknown;
      throw CoreError(
        loginRequired
            ? '抖音搜索需要登录'
            : rateLimited
            ? '抖音搜索请求过于频繁'
            : '抖音搜索暂不可用',
        site: 'douyin',
        kind: kind,
      );
    }
    if (result[field] is! List) throw _invalidSearchResponse();
    return result;
  }

  static CoreError _invalidSearchResponse() => CoreError(
    '抖音搜索响应格式异常',
    site: 'douyin',
    kind: CoreErrorKind.schemaChanged,
  );

  static List<dynamic> _extractCategoryData(String html) {
    final normalized = html.replaceAll('\\"', '"').replaceAll('\\\\', '\\');
    for (final source in <String>[normalized, html]) {
      final marker = source.indexOf('"categoryData"');
      if (marker < 0) continue;
      final start = source.indexOf("[", marker);
      if (start < 0) continue;
      final end = _matchingBracket(source, start);
      if (end < 0) continue;
      try {
        final decoded = json.decode(source.substring(start, end + 1));
        if (decoded is List) return decoded;
      } on FormatException {
        continue;
      }
    }
    throw CoreError(
      "抖音分区数据缺失",
      site: "douyin",
      kind: CoreErrorKind.schemaChanged,
    );
  }

  static int _matchingBracket(String source, int start) {
    var depth = 0;
    var inString = false;
    var escaped = false;
    for (var index = start; index < source.length; index++) {
      final code = source.codeUnitAt(index);
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (code == 0x5c) {
          escaped = true;
        } else if (code == 0x22) {
          inString = false;
        }
      } else if (code == 0x22) {
        inString = true;
      } else if (code == 0x5b) {
        depth++;
      } else if (code == 0x5d) {
        depth--;
        if (depth == 0) return index;
      }
    }
    return -1;
  }

  static Map? _searchMap(Object? value) => value is Map ? value : null;
  static String _searchText(Object? value) =>
      value is String || value is int ? value.toString().trim() : '';
  static String _stableSearchRoomId(Object? value) {
    final id = _searchText(value);
    return RegExp(r'^[1-9][0-9]{0,15}$').hasMatch(id) ? id : '';
  }

  static Uri? _searchProfile(Map user) {
    final id = _searchText(user['sec_uid']);
    return RegExp(r'^[A-Za-z0-9_-]{1,200}$').hasMatch(id)
        ? Uri.https('www.douyin.com', '/user/$id')
        : null;
  }

  static String _searchImage(Object? value) {
    final urls = _searchMap(value)?['url_list'];
    return urls is List && urls.isNotEmpty ? _searchText(urls.first) : '';
  }

  static bool? _searchLiveStatus(Object? value) => switch (_searchText(value)) {
    '2' => true,
    '4' => false,
    _ => null,
  };

  static bool _searchMore(Map value, List items) => switch (value['has_more']) {
    null => items.length >= 10,
    final more => more == true || _searchText(more) == '1',
  };

  @override
  Future<bool> getLiveStatus({required String roomId}) async {
    return (await getRoomStatusSnapshot(roomId: roomId)).live;
  }

  Future<LiveRoomStatus> _webRoomStatus(Object? data) async {
    final live = LiveStatusParser.douyinStatusCode(data) == 2;
    final room = _searchMap(data);
    if (!live || room == null) return const LiveRoomStatus(live: false);
    final roomId = _searchText(room['id_str'] ?? room['id']);
    return LiveRoomStatus(
      live: true,
      showTime: await _resolveStartTime(room, roomId),
    );
  }

  @override
  Future<LiveRoomStatus> getRoomStatusSnapshot({required String roomId}) async {
    var webRid = roomId;
    if (roomId.length > 16) {
      final data = await _getRoomDataByRoomId(roomId);
      final room = data['data']['room'];
      final status = LiveStatusParser.douyinStatusCode(room);
      if (status != 4) {
        return LiveRoomStatus(
          live: status == 2,
          showTime: status == 2 ? _startTime(room) : null,
        );
      }
      webRid = room['owner']['web_rid'].toString();
    }
    try {
      final data = await _getRoomDataByApi(webRid);
      final rooms = data['data'];
      if (rooms is List &&
          rooms.isEmpty &&
          _searchLiveStatus(_searchMap(data['user'])?['live_status']) ==
              false) {
        return const LiveRoomStatus(live: false);
      }
      if (rooms is! List || rooms.isEmpty) invalidPlayback(id);
      return await _webRoomStatus(rooms.first);
    } catch (error) {
      RequestContext.current?.check();
      if (error is CoreError &&
          (error.kind == CoreErrorKind.rateLimited ||
              error.kind == CoreErrorKind.authRequired))
        rethrow;
      final (data, _) = await _getRoomDataByHtml(webRid);
      return _webRoomStatus(data['roomStore']['roomInfo']['room']);
    }
  }

  @override
  Future<List<LiveSuperChatMessage>> getSuperChatMessage({
    required String roomId,
  }) {
    return Future.value(<LiveSuperChatMessage>[]);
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

  // 生成随机的数字
  int generateRandomNumber(int length) {
    var random = Random.secure();
    var values = List<int>.generate(length, (i) => random.nextInt(10));
    StringBuffer stringBuffer = StringBuffer();
    for (var item in values) {
      stringBuffer.write(item);
    }
    return int.tryParse(stringBuffer.toString()) ??
        Random().nextInt(1000000000);
  }
}

class DouyinRoomSearch {
  DouyinRoomSearch._(this._site, this._keyword);

  final DouyinSite _site;
  final String _keyword;
  int? _livePage = 1;
  int? _userPage = 1;
  CoreError? _liveError;
  CoreError? _userError;

  Future<LiveSearchRoomResult> load({bool retry = false}) async {
    final version = _site.statusConfigurationVersion;
    final livePage = _livePage;
    final userPage = _userPage;
    final retryFailed = retry && (_liveError != null || _userError != null);
    final requestLive = livePage != null && (_liveError != null) == retryFailed;
    final requestUsers =
        userPage != null && (_userError != null) == retryFailed;
    final (live, users) = await (
      requestLive
          ? _site._searchSource(
              () => _site._runSearchSource(
                'live',
                () => _site._searchLiveRooms(_keyword, livePage),
              ),
            )
          : Future.value((null as LiveSearchRoomResult?, null as CoreError?)),
      requestUsers
          ? _site._searchSource(
              () => _site.searchAnchors(_keyword, page: userPage),
            )
          : Future.value((null as LiveSearchAnchorResult?, null as CoreError?)),
    ).wait;
    RequestContext.current?.check();
    if (version != _site.statusConfigurationVersion) {
      throw CoreError('抖音搜索账号已变更', kind: CoreErrorKind.cancelled);
    }
    if (requestLive) {
      _liveError = live.$2;
      if (live.$1 case final result?) {
        _livePage = result.hasMore ? livePage + 1 : null;
      }
    }
    if (requestUsers) {
      _userError = users.$2;
      if (users.$1 case final result?) {
        _userPage = result.hasMore ? userPage + 1 : null;
      }
    }
    return LiveSearchRoomResult(
      items: DouyinSite._mergeSearchRooms(
        live.$1?.items ?? [],
        users.$1?.items ?? [],
      ),
      hasMore:
          (_livePage != null && _liveError == null) ||
          (_userPage != null && _userError == null),
      partialFailure: _userError ?? _liveError,
    );
  }
}
