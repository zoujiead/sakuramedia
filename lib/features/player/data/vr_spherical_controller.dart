import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:sakuramedia/features/player/data/vr_playback_mode.dart';

/// iOS 原生球面播放器 PlatformView 的注册名，需与
/// `ios/Runner/VRSphericalPlayer.swift` 中的 `factoryId` 一致。
const String vrSphericalViewType = 'sakuramedia/vr_spherical_view';

/// 原生侧上报的播放快照。
@immutable
class VrPlaybackSnapshot {
  const VrPlaybackSnapshot({
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.isPlaying = false,
    this.isBuffering = true,
    this.isReady = false,
    this.hasEnded = false,
  });

  final Duration position;
  final Duration duration;
  final bool isPlaying;
  final bool isBuffering;
  final bool isReady;
  final bool hasEnded;

  double get durationSeconds => duration.inMilliseconds / 1000;

  double get positionSeconds => position.inMilliseconds / 1000;

  @override
  bool operator ==(Object other) {
    return other is VrPlaybackSnapshot &&
        other.position == position &&
        other.duration == duration &&
        other.isPlaying == isPlaying &&
        other.isBuffering == isBuffering &&
        other.isReady == isReady &&
        other.hasEnded == hasEnded;
  }

  @override
  int get hashCode => Object.hash(
    position,
    duration,
    isPlaying,
    isBuffering,
    isReady,
    hasEnded,
  );
}

/// 单个 PlatformView 的播放控制通道。
///
/// 通道名带 viewId，允许多个球面播放器实例并存（例如退出动画期间上一实例
/// 还没销毁）。所有方法在通道不可用时不抛错，只把错误写进 [error]，避免
/// 播放页因为原生侧异常直接崩掉。
class VrSphericalController {
  VrSphericalController({required this.viewId})
    : _channel = MethodChannel('sakuramedia/vr_player/$viewId'),
      _eventChannel = EventChannel('sakuramedia/vr_player/$viewId/events') {
    _subscription = _eventChannel.receiveBroadcastStream().listen(
      _handleEvent,
      onError: (Object error) => this.error.value = _describe(error),
    );
  }

  final int viewId;
  final MethodChannel _channel;
  final EventChannel _eventChannel;
  final ValueNotifier<VrPlaybackSnapshot> snapshot =
      ValueNotifier<VrPlaybackSnapshot>(const VrPlaybackSnapshot());
  final ValueNotifier<String?> error = ValueNotifier<String?>(null);
  final StreamController<void> _tapController = StreamController<void>.broadcast();

  StreamSubscription<dynamic>? _subscription;
  bool _disposed = false;

  /// 用户在画面上的单击（原生识别后回传，用于显隐浮层）。
  Stream<void> get taps => _tapController.stream;

  Future<void> play() => _invoke('play');

  Future<void> pause() => _invoke('pause');

  Future<void> seek(Duration position) =>
      _invoke('seek', <String, dynamic>{'positionMs': position.inMilliseconds});

  Future<void> setMode(VrPlaybackMode mode) =>
      _invoke('setMode', <String, dynamic>{'mode': mode.wireName});

  Future<void> setControlMode(VrPlaybackControlMode mode) =>
      _invoke('setControlMode', <String, dynamic>{'mode': mode.name});

  Future<void> setStereoDisplay(VrStereoDisplay display) => _invoke(
    'setStereoDisplay',
    <String, dynamic>{
      'display': display == VrStereoDisplay.splitEyes ? 'split' : 'single',
    },
  );

  Future<void> setHorizontalFov(double degrees) =>
      _invoke('setFov', <String, dynamic>{'fov': degrees});

  /// 把当前视角回正到正前方（陀螺仪参考姿态一并重取）。
  Future<void> resetView() => _invoke('resetView');

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _subscription?.cancel();
    _subscription = null;
    try {
      await _channel.invokeMethod<void>('dispose');
    } catch (_) {
      // 原生侧可能已经随视图销毁，这里不关心结果。
    }
    await _tapController.close();
    snapshot.dispose();
    error.dispose();
  }

  Future<void> _invoke(String method, [Map<String, dynamic>? arguments]) async {
    if (_disposed) return;
    try {
      await _channel.invokeMethod<void>(method, arguments);
    } catch (exception) {
      if (exception is MissingPluginException) {
        error.value = 'vr_player_unavailable';
        return;
      }
      error.value = _describe(exception);
    }
  }

  void _handleEvent(Object? event) {
    if (event is! Map) return;
    final payload = event.cast<Object?, Object?>();
    final type = payload['event'];
    if (type == 'state') {
      snapshot.value = VrPlaybackSnapshot(
        position: Duration(milliseconds: _readInt(payload['positionMs'])),
        duration: Duration(milliseconds: _readInt(payload['durationMs'])),
        isPlaying: payload['playing'] == true,
        isBuffering: payload['buffering'] == true,
        isReady: payload['ready'] == true,
        hasEnded: payload['ended'] == true,
      );
      final nativeError = payload['error'];
      if (nativeError is String && nativeError.isNotEmpty) {
        error.value = nativeError;
      }
      return;
    }
    if (type == 'error') {
      final message = payload['message'];
      error.value = message is String && message.isNotEmpty
          ? message
          : 'vr_player_error';
      return;
    }
    if (type == 'tap' && !_tapController.isClosed) {
      _tapController.add(null);
    }
  }

  static int _readInt(Object? value) {
    if (value is int) return value;
    if (value is num) return value.round();
    return 0;
  }

  static String _describe(Object error) {
    if (error is PlatformException) {
      final message = error.message?.trim();
      if (message != null && message.isNotEmpty) return message;
      return error.code;
    }
    return error.toString();
  }
}
