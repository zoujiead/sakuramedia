import 'package:flutter/foundation.dart';

/// 球面投影类型。
///
/// - [sphere360]：整张等距柱状（equirectangular）图像铺满 360° 球面；
/// - [hemisphere180]：只铺满正前方 180° 半球，用于 VR180 片源。
enum VrProjection { sphere360, hemisphere180 }

/// 片源自带的立体排布（不是屏幕上的显示方式）。
enum VrStereoSource { mono, sideBySide, topBottom }

/// 应用内播放模式：普通 2D 与 6 种 VR 球面组合。
enum VrPlaybackMode {
  normal2d('normal2d', null, VrStereoSource.mono),
  vr360Mono('vr360_mono', VrProjection.sphere360, VrStereoSource.mono),
  vr360SideBySide(
    'vr360_sbs',
    VrProjection.sphere360,
    VrStereoSource.sideBySide,
  ),
  vr360TopBottom('vr360_tb', VrProjection.sphere360, VrStereoSource.topBottom),
  vr180Mono('vr180_mono', VrProjection.hemisphere180, VrStereoSource.mono),
  vr180SideBySide(
    'vr180_sbs',
    VrProjection.hemisphere180,
    VrStereoSource.sideBySide,
  ),
  vr180TopBottom(
    'vr180_tb',
    VrProjection.hemisphere180,
    VrStereoSource.topBottom,
  );

  const VrPlaybackMode(this.wireName, this.projection, this.stereoSource);

  /// 与 iOS 原生侧约定的模式标识，两端必须保持一致。
  final String wireName;
  final VrProjection? projection;
  final VrStereoSource stereoSource;

  bool get isVr => projection != null;

  /// 支持 VR 的模式（供菜单按投影分组展示）。
  static List<VrPlaybackMode> forProjection(VrProjection projection) {
    return values
        .where((VrPlaybackMode mode) => mode.projection == projection)
        .toList(growable: false);
  }

  static VrPlaybackMode fromWireName(String? wireName) {
    for (final VrPlaybackMode mode in values) {
      if (mode.wireName == wireName) {
        return mode;
      }
    }
    return VrPlaybackMode.normal2d;
  }
}

/// 视角控制方式。
enum VrPlaybackControlMode {
  /// 只用手指拖动。
  touch,

  /// 只跟随陀螺仪。
  gyro,

  /// 手指与陀螺仪同时生效（手指位移叠加在陀螺仪姿态上）。
  both,
}

/// 屏幕上的立体显示方式。
enum VrStereoDisplay {
  /// 单眼：只显示左眼画面，普通手机观看。
  singleEye,

  /// 双眼分屏：左右各一屏，配合 VR 眼镜盒使用。
  splitEyes,
}

/// 当前平台是否支持应用内 VR 球面播放。
///
/// 球面重投影走 iOS 原生 Metal 渲染（`ios/Runner/VRSphericalPlayer.swift`），
/// 其余平台暂未实现，返回 false 时播放器顶栏的 VR 入口不出现。
bool get isVrPlaybackSupported =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;
