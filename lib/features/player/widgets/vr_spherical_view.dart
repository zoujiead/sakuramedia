import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:sakuramedia/features/player/data/vr_playback_mode.dart';
import 'package:sakuramedia/features/player/data/vr_spherical_controller.dart';

/// 内嵌的 iOS 球面视频视图。
///
/// 原生侧（`VRSphericalPlayer.swift`）持有 AVPlayer + Metal 渲染器，负责解码、
/// 球面重投影、手势与陀螺仪姿态；这里只负责创建视图并把模式变更透传下去。
/// 视图创建参数一次性传入，避免首帧前多次往返。
class VrSphericalView extends StatefulWidget {
  const VrSphericalView({
    super.key,
    required this.url,
    required this.headers,
    required this.mode,
    required this.startPosition,
    required this.controlMode,
    required this.stereoDisplay,
    required this.horizontalFovDegrees,
    required this.onControllerChanged,
    this.autoplay = true,
  });

  final String url;
  final Map<String, String> headers;
  final VrPlaybackMode mode;
  final Duration startPosition;
  final VrPlaybackControlMode controlMode;
  final VrStereoDisplay stereoDisplay;
  final double horizontalFovDegrees;
  final ValueChanged<VrSphericalController?> onControllerChanged;
  final bool autoplay;

  @override
  State<VrSphericalView> createState() => _VrSphericalViewState();
}

class _VrSphericalViewState extends State<VrSphericalView> {
  VrSphericalController? _controller;

  @override
  void didUpdateWidget(covariant VrSphericalView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final controller = _controller;
    if (controller == null) return;
    if (oldWidget.mode != widget.mode) {
      controller.setMode(widget.mode);
    }
    if (oldWidget.controlMode != widget.controlMode) {
      controller.setControlMode(widget.controlMode);
    }
    if (oldWidget.stereoDisplay != widget.stereoDisplay) {
      controller.setStereoDisplay(widget.stereoDisplay);
    }
    if ((oldWidget.horizontalFovDegrees - widget.horizontalFovDegrees).abs() >
        0.01) {
      controller.setHorizontalFov(widget.horizontalFovDegrees);
    }
  }

  @override
  void dispose() {
    _controller = null;
    super.dispose();
  }

  void _handlePlatformViewCreated(int viewId) {
    final controller = VrSphericalController(viewId: viewId);
    _controller = controller;
    widget.onControllerChanged(controller);
  }

  @override
  Widget build(BuildContext context) {
    return UiKitView(
      viewType: vrSphericalViewType,
      creationParams: <String, dynamic>{
        'url': widget.url,
        'headers': widget.headers,
        'mode': widget.mode.wireName,
        'startPositionMs': widget.startPosition.inMilliseconds,
        'controlMode': widget.controlMode.name,
        'stereoDisplay': widget.stereoDisplay == VrStereoDisplay.splitEyes
            ? 'split'
            : 'single',
        'fov': widget.horizontalFovDegrees,
        'autoplay': widget.autoplay,
      },
      creationParamsCodec: const StandardMessageCodec(),
      onPlatformViewCreated: _handlePlatformViewCreated,
    );
  }
}
