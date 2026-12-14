class LivePlayQuality {
  /// 清晰度
  final String quality;

  /// Stable provider quality/rate identity; display labels can change.
  final String? id;

  /// 清晰度信息
  final dynamic data;

  final int sort;

  LivePlayQuality({
    required this.quality,
    this.id,
    required this.data,
    this.sort = 0,
  });

  // Provider payloads can contain signed URLs, cookies and chat credentials.
  @override
  String toString() => 'LivePlayQuality(sort: $sort)';
}
