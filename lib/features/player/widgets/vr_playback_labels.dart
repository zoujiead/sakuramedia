import 'package:sakuramedia/features/player/data/external_player_models.dart';
import 'package:sakuramedia/features/player/data/vr_playback_mode.dart';
import 'package:sakuramedia/l10n/app_localizations.dart';

/// 播放模式 / 控制方式 / 显示方式的界面文案。
///
/// 单独放 widgets 层：模式本身是数据（原生通道要用它的 wireName），文案属于
/// 展示，跟 l10n 绑在一起更内聚。
String vrPlaybackModeLabel(AppLocalizations l10n, VrPlaybackMode mode) {
  return switch (mode) {
    VrPlaybackMode.normal2d => l10n.vrPlayerModeNormal2d,
    VrPlaybackMode.vr360Mono => l10n.vrPlayerMode360Mono,
    VrPlaybackMode.vr360SideBySide => l10n.vrPlayerMode360SideBySide,
    VrPlaybackMode.vr360TopBottom => l10n.vrPlayerMode360TopBottom,
    VrPlaybackMode.vr180Mono => l10n.vrPlayerMode180Mono,
    VrPlaybackMode.vr180SideBySide => l10n.vrPlayerMode180SideBySide,
    VrPlaybackMode.vr180TopBottom => l10n.vrPlayerMode180TopBottom,
  };
}

String vrPlaybackControlModeLabel(
  AppLocalizations l10n,
  VrPlaybackControlMode mode,
) {
  return switch (mode) {
    VrPlaybackControlMode.touch => l10n.vrPlayerControlTouch,
    VrPlaybackControlMode.gyro => l10n.vrPlayerControlGyro,
    VrPlaybackControlMode.both => l10n.vrPlayerControlBoth,
  };
}

String vrStereoDisplayLabel(AppLocalizations l10n, VrStereoDisplay display) {
  return switch (display) {
    VrStereoDisplay.singleEye => l10n.vrPlayerStereoDisplaySingle,
    VrStereoDisplay.splitEyes => l10n.vrPlayerStereoDisplaySplit,
  };
}

/// 播放线路短标签，复用外部播放器的既有文案，避免重复维护。
String vrDeliveryModeLabel(AppLocalizations l10n, ExternalPlaybackMode mode) {
  return switch (mode) {
    ExternalPlaybackMode.followBackend => l10n.externalPlayerModeFollowBackendTitle,
    ExternalPlaybackMode.proxy => l10n.externalPlayerModeProxyTitle,
    ExternalPlaybackMode.redirect => l10n.externalPlayerModeRedirectTitle,
  };
}

/// 播放线路说明文字（面板副标题）。
String vrDeliveryModeDescription(
  AppLocalizations l10n,
  ExternalPlaybackMode mode,
) {
  return switch (mode) {
    ExternalPlaybackMode.followBackend =>
      l10n.externalPlayerModeFollowBackendDescription,
    ExternalPlaybackMode.proxy => l10n.externalPlayerModeProxyDescription,
    ExternalPlaybackMode.redirect => l10n.externalPlayerModeRedirectDescription,
  };
}
