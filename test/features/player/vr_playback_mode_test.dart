import 'package:flutter_test/flutter_test.dart';
import 'package:sakuramedia/features/player/data/vr_playback_mode.dart';

/// VR 播放模式的纯规则：与原生约定的 wireName、投影/立体拆分、分组。
/// 这些值一旦漂移，Dart 与 `VRSphericalPlayer.swift` 就会各说各话，故单测兜住。
void main() {
  test('每个模式都能被自己的 wireName 还原', () {
    for (final mode in VrPlaybackMode.values) {
      expect(VrPlaybackMode.fromWireName(mode.wireName), mode);
    }
  });

  test('未知或空的 wireName 回落到普通 2D', () {
    expect(VrPlaybackMode.fromWireName(null), VrPlaybackMode.normal2d);
    expect(VrPlaybackMode.fromWireName(''), VrPlaybackMode.normal2d);
    expect(VrPlaybackMode.fromWireName('vr720_mono'), VrPlaybackMode.normal2d);
  });

  test('投影与立体排布拆分正确', () {
    expect(VrPlaybackMode.vr360Mono.projection, VrProjection.sphere360);
    expect(VrPlaybackMode.vr360Mono.stereoSource, VrStereoSource.mono);
    expect(VrPlaybackMode.vr360SideBySide.projection, VrProjection.sphere360);
    expect(
      VrPlaybackMode.vr360SideBySide.stereoSource,
      VrStereoSource.sideBySide,
    );
    expect(VrPlaybackMode.vr360TopBottom.stereoSource, VrStereoSource.topBottom);
    expect(VrPlaybackMode.vr180Mono.projection, VrProjection.hemisphere180);
    expect(VrPlaybackMode.vr180SideBySide.stereoSource, VrStereoSource.sideBySide);
    expect(VrPlaybackMode.vr180TopBottom.stereoSource, VrStereoSource.topBottom);
  });

  test('普通 2D 不算 VR，其余六种都算', () {
    expect(VrPlaybackMode.normal2d.isVr, isFalse);
    final vrModes = VrPlaybackMode.values.where((mode) => mode.isVr).toList();
    expect(vrModes.length, 6);
  });

  test('360 与 180 各三种模式', () {
    expect(VrPlaybackMode.forProjection(VrProjection.sphere360).length, 3);
    expect(VrPlaybackMode.forProjection(VrProjection.hemisphere180).length, 3);
  });
}
