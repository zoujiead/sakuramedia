import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sakuramedia/features/player/data/external_player_models.dart';
import 'package:sakuramedia/features/player/data/vr_playback_mode.dart';
import 'package:sakuramedia/features/shared/providers/provider_helpers.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// VR 播放器偏好：上次选的播放模式、控制方式、显示方式、视野与播放线路。
///
/// **刻意语义**：写入走「先改内存、再写盘、写盘失败静默」，选择立即可用；
/// 读盘失败一律回落到默认值，不弹错。
@immutable
class VrPlayerPreference {
  const VrPlayerPreference({
    this.mode = VrPlaybackMode.vr360Mono,
    this.controlMode = VrPlaybackControlMode.both,
    this.stereoDisplay = VrStereoDisplay.singleEye,
    this.horizontalFovDegrees = defaultHorizontalFovDegrees,
    this.deliveryMode = ExternalPlaybackMode.followBackend,
  });

  static const double defaultHorizontalFovDegrees = 90;
  static const double minHorizontalFovDegrees = 45;
  static const double maxHorizontalFovDegrees = 110;

  final VrPlaybackMode mode;
  final VrPlaybackControlMode controlMode;
  final VrStereoDisplay stereoDisplay;
  final double horizontalFovDegrees;

  /// 播放线路：跟随后端 / 直连 / 后端代理。仅对后端签名 play_url 生效。
  final ExternalPlaybackMode deliveryMode;

  VrPlayerPreference copyWith({
    VrPlaybackMode? mode,
    VrPlaybackControlMode? controlMode,
    VrStereoDisplay? stereoDisplay,
    double? horizontalFovDegrees,
    ExternalPlaybackMode? deliveryMode,
  }) {
    return VrPlayerPreference(
      mode: mode ?? this.mode,
      controlMode: controlMode ?? this.controlMode,
      stereoDisplay: stereoDisplay ?? this.stereoDisplay,
      horizontalFovDegrees:
          horizontalFovDegrees ?? this.horizontalFovDegrees,
      deliveryMode: deliveryMode ?? this.deliveryMode,
    );
  }

  double clampFov(double value) {
    return value
        .clamp(minHorizontalFovDegrees, maxHorizontalFovDegrees)
        .toDouble();
  }

  @override
  bool operator ==(Object other) {
    return other is VrPlayerPreference &&
        other.mode == mode &&
        other.controlMode == controlMode &&
        other.stereoDisplay == stereoDisplay &&
        other.horizontalFovDegrees == horizontalFovDegrees &&
        other.deliveryMode == deliveryMode;
  }

  @override
  int get hashCode => Object.hash(
    mode,
    controlMode,
    stereoDisplay,
    horizontalFovDegrees,
    deliveryMode,
  );
}

final vrPlayerPreferenceProvider =
    AsyncNotifierProvider<VrPlayerPreferenceNotifier, VrPlayerPreference>(
      VrPlayerPreferenceNotifier.new,
      retry: kNoAsyncNotifierRetry,
    );

class VrPlayerPreferenceNotifier extends AsyncNotifier<VrPlayerPreference> {
  static const String _modeKey = 'vr_player.mode';
  static const String _controlModeKey = 'vr_player.control_mode';
  static const String _stereoDisplayKey = 'vr_player.stereo_display';
  static const String _fovKey = 'vr_player.horizontal_fov';
  static const String _deliveryModeKey = 'vr_player.delivery_mode';

  @override
  Future<VrPlayerPreference> build() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      return VrPlayerPreference(
        mode: VrPlaybackMode.fromWireName(preferences.getString(_modeKey)),
        controlMode: _controlModeFromName(
          preferences.getString(_controlModeKey),
        ),
        stereoDisplay: _stereoDisplayFromName(
          preferences.getString(_stereoDisplayKey),
        ),
        horizontalFovDegrees:
            preferences.getDouble(_fovKey) ??
            VrPlayerPreference.defaultHorizontalFovDegrees,
        deliveryMode: _deliveryModeFromName(
          preferences.getString(_deliveryModeKey),
        ),
      );
    } catch (_) {
      return const VrPlayerPreference();
    }
  }

  Future<void> selectMode(VrPlaybackMode mode) async {
    final current = _current;
    if (current.mode == mode) return;
    state = AsyncData(current.copyWith(mode: mode));
    await _persist((prefs) => prefs.setString(_modeKey, mode.wireName));
  }

  Future<void> selectControlMode(VrPlaybackControlMode mode) async {
    final current = _current;
    if (current.controlMode == mode) return;
    state = AsyncData(current.copyWith(controlMode: mode));
    await _persist((prefs) => prefs.setString(_controlModeKey, mode.name));
  }

  Future<void> selectStereoDisplay(VrStereoDisplay display) async {
    final current = _current;
    if (current.stereoDisplay == display) return;
    state = AsyncData(current.copyWith(stereoDisplay: display));
    await _persist((prefs) => prefs.setString(_stereoDisplayKey, display.name));
  }

  Future<void> updateHorizontalFov(double degrees) async {
    final current = _current;
    final clamped = current.clampFov(degrees);
    if ((current.horizontalFovDegrees - clamped).abs() < 0.01) return;
    state = AsyncData(current.copyWith(horizontalFovDegrees: clamped));
    await _persist((prefs) => prefs.setDouble(_fovKey, clamped));
  }

  Future<void> selectDeliveryMode(ExternalPlaybackMode mode) async {
    final current = _current;
    if (current.deliveryMode == mode) return;
    state = AsyncData(current.copyWith(deliveryMode: mode));
    await _persist((prefs) => prefs.setString(_deliveryModeKey, mode.name));
  }

  VrPlayerPreference get _current {
    return state.asData?.value ?? const VrPlayerPreference();
  }

  Future<void> _persist(
    Future<void> Function(SharedPreferences preferences) write,
  ) async {
    try {
      await write(await SharedPreferences.getInstance());
    } catch (_) {
      // 忽略持久化失败，保持内存态可用。
    }
  }

  static VrPlaybackControlMode _controlModeFromName(String? name) {
    for (final mode in VrPlaybackControlMode.values) {
      if (mode.name == name) return mode;
    }
    return VrPlaybackControlMode.both;
  }

  static VrStereoDisplay _stereoDisplayFromName(String? name) {
    for (final display in VrStereoDisplay.values) {
      if (display.name == name) return display;
    }
    return VrStereoDisplay.singleEye;
  }

  static ExternalPlaybackMode _deliveryModeFromName(String? name) {
    for (final mode in ExternalPlaybackMode.values) {
      if (mode.name == name) return mode;
    }
    return ExternalPlaybackMode.followBackend;
  }
}
