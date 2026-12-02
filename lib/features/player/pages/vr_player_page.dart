import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sakuramedia/core/format/media_timecode.dart';
import 'package:sakuramedia/features/player/data/external_player_models.dart';
import 'package:sakuramedia/features/player/data/vr_playback_mode.dart';
import 'package:sakuramedia/features/player/widgets/vr_playback_labels.dart';
import 'package:sakuramedia/features/player/widgets/vr_playback_sheet.dart';
import 'package:sakuramedia/features/player/providers/vr_player_preference_provider.dart';
import 'package:sakuramedia/features/player/data/vr_spherical_controller.dart';
import 'package:sakuramedia/features/player/widgets/vr_spherical_view.dart';
import 'package:sakuramedia/features/player/widgets/landscape_player_system_ui.dart';
import 'package:sakuramedia/features/player/widgets/movie_player_menu_widgets.dart';
import 'package:sakuramedia/features/player/widgets/vr_playback_labels.dart';
import 'package:sakuramedia/l10n/app_localizations.dart';
import 'package:sakuramedia/theme.dart';
import 'package:sakuramedia/widgets/base/actions/app_button.dart';
import 'package:sakuramedia/widgets/base/interaction/app_interactive_surface.dart';
import 'package:sakuramedia/widgets/base/media/video/video_loading_indicator.dart';

/// 打开 VR 球面播放页所需的全部参数。
///
/// 播放地址由上一层播放器解析好后直接带进来（115 直链等地址带时效，重解析
/// 可能拿到不同链接），因此这里不做二次请求；进度回调直接复用上一层播放器
/// 的进度上报链路，服务端的续播记录不会因为进 VR 而中断。
class VrPlayerLaunch {
  const VrPlayerLaunch({
    required this.url,
    required this.headers,
    required this.title,
    required this.startPosition,
    required this.mode,
    this.onPositionChanged,
    this.onPlayingChanged,
  });

  final String url;
  final Map<String, String> headers;
  final String title;
  final Duration startPosition;
  final VrPlaybackMode mode;
  final ValueChanged<Duration>? onPositionChanged;
  final ValueChanged<bool>? onPlayingChanged;
}

/// 应用内 VR 球面播放页（仅 iOS）。
///
/// 画面由原生 Metal 渲染器负责重投影，这里只做浮层控件：返回、播放模式、
/// 重置视角、播放/暂停与进度条。退出时把当前位置回传给上一层播放器，继续
/// 用原播放器接着放。
class VrPlayerPage extends ConsumerStatefulWidget {
  const VrPlayerPage({super.key, required this.launch});

  final VrPlayerLaunch launch;

  @override
  ConsumerState<VrPlayerPage> createState() => _VrPlayerPageState();
}

class _VrPlayerPageState extends ConsumerState<VrPlayerPage> {
  static const Duration _controlsAutoHideDelay = Duration(seconds: 4);

  VrSphericalController? _controller;
  late VrPlaybackMode _mode;
  late ExternalPlaybackMode _deliveryMode;
  late String _resolvedUrl;
  Duration _restartPosition = Duration.zero;
  bool _deliveryInitialized = false;
  final ValueNotifier<bool> _controlsVisible = ValueNotifier<bool>(true);
  Timer? _hideTimer;
  StreamSubscription<void>? _tapSubscription;
  double? _seekDraftSeconds;
  bool _exitRequested = false;

  @override
  void initState() {
    super.initState();
    _mode = widget.launch.mode;
    _deliveryMode = ExternalPlaybackMode.followBackend;
    _resolvedUrl = widget.launch.url;
    enterLandscapePlayerSystemUi();
    _scheduleControlsAutoHide();
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _tapSubscription?.cancel();
    _controlsVisible.dispose();
    _controller?.dispose();
    // 退出 VR 后回到的仍是在横屏沉浸态的上层播放页，这里不要 restore 系统 UI
    // （否则状态栏会盖在播放页上、方向锁也会被解除），保持沉浸横屏即可；
    // 播放页自身 dispose 时会恢复系统状态栏与方向。
    enterLandscapePlayerSystemUi();
    super.dispose();
  }

  void _handleControllerChanged(VrSphericalController? controller) {
    final previous = _controller;
    if (identical(previous, controller)) return;
    _tapSubscription?.cancel();
    _controller = controller;
    if (previous != null) {
      unawaited(previous.dispose());
    }
    if (controller == null) return;
    _tapSubscription = controller.taps.listen((_) => _toggleControls());
    controller.snapshot.addListener(_handleSnapshotChanged);
  }

  void _handleSnapshotChanged() {
    final snapshot = _controller?.snapshot.value;
    if (snapshot == null) return;
    widget.launch.onPositionChanged?.call(snapshot.position);
  }

  void _toggleControls() {
    _controlsVisible.value = !_controlsVisible.value;
    if (_controlsVisible.value) {
      _scheduleControlsAutoHide();
    } else {
      _hideTimer?.cancel();
    }
  }

  void _scheduleControlsAutoHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(_controlsAutoHideDelay, () {
      if (!mounted) return;
      final snapshot = _controller?.snapshot.value;
      if (snapshot != null && !snapshot.isPlaying) return;
      _controlsVisible.value = false;
    });
  }

  Future<void> _togglePlayPause() async {
    final controller = _controller;
    if (controller == null) return;
    final snapshot = controller.snapshot.value;
    if (snapshot.isPlaying) {
      await controller.pause();
      widget.launch.onPlayingChanged?.call(false);
    } else {
      await controller.play();
      widget.launch.onPlayingChanged?.call(true);
    }
    _scheduleControlsAutoHide();
  }

  Future<void> _openModeSheet() async {
    _hideTimer?.cancel();
    final selected = await showVrPlaybackSheet(context);
    if (!mounted) return;
    if (selected == null) {
      _scheduleControlsAutoHide();
      return;
    }
    if (!selected.isVr) {
      // 选「普通 2D 播放」等价于退出 VR。
      await _handleExit();
      return;
    }
    setState(() => _mode = selected);
    _scheduleControlsAutoHide();
  }

  Future<void> _openDeliverySheet() async {
    _hideTimer?.cancel();
    final selected = await showVrDeliverySheet(context);
    if (!mounted) return;
    _scheduleControlsAutoHide();
    if (selected == null || selected == _deliveryMode) return;
    // 偏好写入触发 build 里的 _syncDeliveryMode：按当前进度重建原生视图。
    await ref
        .read(vrPlayerPreferenceProvider.notifier)
        .selectDeliveryMode(selected);
  }

  Future<void> _handleResetView() async {
    await _controller?.resetView();
    _scheduleControlsAutoHide();
  }

  Future<void> _handleExit() async {
    if (_exitRequested) return;
    _exitRequested = true;
    _hideTimer?.cancel();
    final controller = _controller;
    final position =
        controller?.snapshot.value.position ?? widget.launch.startPosition;
    if (controller != null) {
      await controller.pause();
      widget.launch.onPlayingChanged?.call(false);
    }
    if (!mounted) return;
    Navigator.of(context).pop(position);
  }

  Future<void> _seekTo(double seconds) async {
    final controller = _controller;
    if (controller == null) return;
    await controller.seek(Duration(milliseconds: (seconds * 1000).round()));
    _scheduleControlsAutoHide();
  }

  @override
  Widget build(BuildContext context) {
    final preference =
        ref.watch(vrPlayerPreferenceProvider).asData?.value ??
        const VrPlayerPreference();
    // 线路首次随偏好加载，之后每次切换都用当前进度重建原生视图。
    _syncDeliveryMode(preference.deliveryMode);

    return wrapWithPlayerImmersiveOverlay(
      Scaffold(
        backgroundColor: Colors.black,
        body: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            VrSphericalView(
              key: ValueKey<String>('vr-${_resolvedUrl}'),
              url: _resolvedUrl,
              headers: widget.launch.headers,
              mode: _mode,
              startPosition: _restartPosition,
              controlMode: preference.controlMode,
              stereoDisplay: preference.stereoDisplay,
              horizontalFovDegrees: preference.horizontalFovDegrees,
              onControllerChanged: _handleControllerChanged,
            ),
            _buildStatusOverlay(),
            ValueListenableBuilder<bool>(
              valueListenable: _controlsVisible,
              builder: (BuildContext context, bool visible, _) {
                return AnimatedOpacity(
                  opacity: visible ? 1 : 0,
                  duration: const Duration(milliseconds: 180),
                  child: IgnorePointer(
                    ignoring: !visible,
                    child: _buildControls(context),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  /// 让原生视图的播放地址跟随线路偏好。
  ///
  /// url 是 PlatformView 的创建参数，切换必须重建：这里记下切换瞬间的进度，
  /// 新视图用 [ValueKey] + 新 url 重建并从该进度续播，退出回传不受影响。
  void _syncDeliveryMode(ExternalPlaybackMode target) {
    if (_deliveryInitialized && target == _deliveryMode) return;
    if (_deliveryInitialized) {
      _restartPosition =
          _controller?.snapshot.value.position ?? widget.launch.startPosition;
    }
    _deliveryInitialized = true;
    _deliveryMode = target;
    _resolvedUrl = target.applyToUrl(widget.launch.url);
  }

  Widget _buildStatusOverlay() {
    final controller = _controller;
    if (controller == null) {
      return const _VrStatusOverlay();
    }
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[
        controller.snapshot,
        controller.error,
      ]),
      builder: (BuildContext context, _) {
        final snapshot = controller.snapshot.value;
        final error = controller.error.value;
        if (error != null) {
          return _VrErrorOverlay(
            message: _errorMessageFor(context, error),
            onExit: _handleExit,
          );
        }
        if (!snapshot.isReady || snapshot.isBuffering) {
          return const _VrStatusOverlay();
        }
        return const SizedBox.shrink();
      },
    );
  }

  String _errorMessageFor(BuildContext context, String? raw) {
    final l10n = AppLocalizations.of(context);
    if (raw == 'vr_player_unavailable') {
      return l10n.vrPlayerUnavailable;
    }
    if (raw == 'no_video_frames') {
      return l10n.vrPlayerErrorNoFrames;
    }
    final detail = (raw ?? '').trim();
    return detail.isEmpty ? l10n.vrPlayerError : '${l10n.vrPlayerError}\n$detail';
  }

  Widget _buildControls(BuildContext context) {
    final controller = _controller;
    final l10n = AppLocalizations.of(context);
    final overlayTokens = context.appOverlayTokens;
    final spacing = context.appSpacing;

    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        // 遮罩只负责视觉渐变，手势全部透传给底层 PlatformView：
        // 拖动/捏合用于转动视角与缩放 FOV，单击由原生 tap 上报负责控制层显隐。
        // 若这里用 HitTestBehavior.opaque 的 GestureDetector，会在控制层显示期间
        // 吞掉所有触摸，导致原生收不到 pan/pinch，表现为「控制条在就不能拖视角」。
        Positioned.fill(
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: <Color>[
                    Colors.black.withValues(alpha: 0.6),
                    Colors.black.withValues(alpha: 0),
                    Colors.black.withValues(alpha: 0),
                    Colors.black.withValues(alpha: 0.72),
                  ],
                  stops: const <double>[0, 0.28, 0.62, 1],
                ),
              ),
            ),
          ),
        ),
        SafeArea(
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: overlayTokens.playerControlBarHorizontalInset,
              vertical: spacing.sm,
            ),
            child: Column(
              children: <Widget>[
                Row(
                  children: <Widget>[
                    _VrOverlayIconButton(
                      icon: Icons.arrow_back_ios_new_rounded,
                      tooltip: l10n.vrPlayerExit,
                      onPressed: _handleExit,
                    ),
                    SizedBox(width: spacing.sm),
                    Expanded(
                      child: Text(
                        widget.launch.title,
                        style: context.appText.bodyBold.copyWith(
                          color: context.appTextPalette.onMedia,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    MoviePlayerControlTextButton(
                      label: '${l10n.vrPlayerDeliverySwitch}: ${vrDeliveryModeLabel(l10n, _deliveryMode)}',
                      active: _deliveryMode != ExternalPlaybackMode.followBackend,
                      onTap: _openDeliverySheet,
                    ),
                    MoviePlayerControlTextButton(
                      label: vrPlaybackModeLabel(l10n, _mode),
                      active: true,
                      onTap: _openModeSheet,
                    ),
                    MoviePlayerControlTextButton(
                      label: l10n.vrPlayerResetView,
                      active: false,
                      onTap: _handleResetView,
                    ),
                  ],
                ),
                const Spacer(),
                if (controller != null)
                  ValueListenableBuilder<VrPlaybackSnapshot>(
                    valueListenable: controller.snapshot,
                    builder:
                        (BuildContext context, VrPlaybackSnapshot snapshot, _) {
                          return _buildBottomBar(context, snapshot);
                        },
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildBottomBar(
    BuildContext context,
    VrPlaybackSnapshot snapshot,
  ) {
    final durationSeconds = snapshot.duration.inMilliseconds / 1000;
    final maxSeconds = durationSeconds > 0 ? durationSeconds : 1.0;
    final spacing = context.appSpacing;
    final currentSeconds =
        (_seekDraftSeconds ?? (snapshot.position.inMilliseconds / 1000))
            .clamp(0.0, maxSeconds)
            .toDouble();
    return Row(
      children: <Widget>[
        _VrOverlayIconButton(
          icon: snapshot.isPlaying
              ? Icons.pause_rounded
              : Icons.play_arrow_rounded,
          tooltip: snapshot.isPlaying
              ? AppLocalizations.of(context).vrPlayerPause
              : AppLocalizations.of(context).vrPlayerPlay,
          onPressed: _togglePlayPause,
        ),
        SizedBox(width: spacing.sm),
        Text(
          formatMediaTimecode(currentSeconds.round()),
          style: context.appText.caption.copyWith(
            color: context.appTextPalette.onMedia,
          ),
        ),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 3,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
            ),
            child: Slider(
              key: const Key('vr-player-seek-slider'),
              value: currentSeconds,
              max: maxSeconds,
              onChanged: durationSeconds > 0
                  ? (double value) => setState(() => _seekDraftSeconds = value)
                  : null,
              onChangeEnd: (double value) {
                setState(() => _seekDraftSeconds = null);
                _seekTo(value);
              },
            ),
          ),
        ),
        Text(
          formatMediaTimecode(durationSeconds.round()),
          style: context.appText.caption.copyWith(
            color: context.appTextPalette.onMedia,
          ),
        ),
      ],
    );
  }
}

class _VrOverlayIconButton extends StatelessWidget {
  const _VrOverlayIconButton({
    required this.icon,
    required this.onPressed,
    this.tooltip,
  });

  final IconData icon;
  final VoidCallback onPressed;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final button = AppInteractiveSurface(
      onTap: onPressed,
      child: SizedBox(
        width: context.appOverlayTokens.playerBackBadgeMinHeight,
        height: context.appOverlayTokens.playerBackBadgeMinHeight,
        child: Icon(
          icon,
          size: context.appComponentTokens.iconSizeMd,
          color: context.appTextPalette.onMedia,
        ),
      ),
    );
    if (tooltip == null || tooltip!.isEmpty) {
      return button;
    }
    return Tooltip(message: tooltip!, child: button);
  }
}

class _VrStatusOverlay extends StatelessWidget {
  const _VrStatusOverlay();

  @override
  Widget build(BuildContext context) {
    return const IgnorePointer(
      child: Center(child: VideoLoadingIndicator()),
    );
  }
}

class _VrErrorOverlay extends StatelessWidget {
  const _VrErrorOverlay({required this.message, required this.onExit});

  final String message;
  final VoidCallback onExit;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: context.appColors.mediaOverlayStrong,
      child: Center(
        child: Padding(
          padding: EdgeInsets.all(context.appSpacing.xl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.error_outline_rounded,
                size: context.appComponentTokens.iconSize2xl,
                color: context.appTextPalette.onMedia,
              ),
              SizedBox(height: context.appSpacing.md),
              Text(
                message,
                textAlign: TextAlign.center,
                style: context.appText.body.copyWith(
                  color: context.appTextPalette.onMedia,
                ),
              ),
              SizedBox(height: context.appSpacing.xl),
              AppButton(
                label: AppLocalizations.of(context).vrPlayerExit,
                onPressed: onExit,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
