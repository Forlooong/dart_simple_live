class LivePlayUrl {
  /// 播放地址
  final List<String> urls;

  /// 请求头
  final Map<String, String>? headers;

  LivePlayUrl({
    required this.urls,
    this.headers,
  });

  // Provider payloads can contain signed URLs, cookies and chat credentials.
  @override
  String toString() =>
      'LivePlayUrl(lines: ${urls.length}, headers: ${headers?.length ?? 0})';
}
