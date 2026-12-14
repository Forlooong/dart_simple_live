import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// A room owns the native events only while its player is alive. No polling.
class LivePictureInPicture {
  LivePictureInPicture({required this.onChanged, required this.onPlayback});

  static const channel = MethodChannel('simple_live/pip');
  static LivePictureInPicture? _owner;
  final ValueChanged<bool> onChanged;
  final ValueChanged<bool> onPlayback;
  final available = ValueNotifier(false);
  final active = ValueNotifier(false);
  int? _entryAtEvent;
  bool _disposed = false;
  int _events = 0;

  bool get startingOrActive => _entryAtEvent == _events || active.value;
  bool get _current => !_disposed && identical(_owner, this);

  Future<void> attach() async {
    if (_disposed ||
        (defaultTargetPlatform != TargetPlatform.android &&
            defaultTargetPlatform != TargetPlatform.iOS)) {
      return;
    }
    _owner = this;
    channel.setMethodCallHandler(_handleEvent);
    final supported = await _invoke('available');
    if (_current) available.value = supported;
  }

  Future<void> _handleEvent(MethodCall call) async {
    if (!_current || call.arguments is! bool) return;
    final value = call.arguments as bool;
    switch (call.method) {
      case 'changed':
        final confirming = _entryAtEvent == _events;
        _events++;
        if (confirming && !value && !active.value) {
          // The app may already be in the background waiting for this result.
          onChanged(false);
        } else {
          _setActive(value);
        }
      case 'playback':
        if (startingOrActive) onPlayback(value);
    }
  }

  void _setActive(bool value) {
    if (!_current || active.value == value) return;
    active.value = value;
    onChanged(value);
  }

  Future<bool> enter({
    required int width,
    required int height,
    required int? textureId,
    required bool playing,
  }) async {
    if (!_current || !available.value || width <= 0 || height <= 0) {
      return false;
    }
    if (defaultTargetPlatform == TargetPlatform.iOS &&
        (textureId == null || textureId < 0)) {
      return false;
    }
    if (_entryAtEvent != null || active.value) return startingOrActive;
    final before = _entryAtEvent = _events;
    try {
      final accepted = await _invoke('enter', {
        'width': width,
        'height': height,
        'textureId': textureId,
        'playing': playing,
      });
      if (!_current) return false;
      // Native entry/exit may have arrived while awaiting the method result.
      if (before == _events && accepted) _setActive(true);
      return active.value;
    } finally {
      _entryAtEvent = null;
      if (_current && before == _events && !active.value) onChanged(false);
    }
  }

  void updatePlaying(bool playing) {
    if (_current &&
        startingOrActive &&
        defaultTargetPlatform == TargetPlatform.iOS) {
      unawaited(_invoke('playing', playing));
    }
  }

  Future<bool> _invoke(String method, [Object? arguments]) async {
    try {
      return await channel.invokeMethod<bool>(method, arguments) == true;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  void dispose() {
    if (_disposed) return;
    if (_current) {
      _owner = null;
      channel.setMethodCallHandler(null);
      if (startingOrActive) unawaited(_invoke('close'));
    }
    _disposed = true;
    active.dispose();
    available.dispose();
  }
}
