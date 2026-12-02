import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sakuramedia/features/player/data/vr_playback_mode.dart';
import 'package:sakuramedia/features/player/widgets/vr_playback_labels.dart';
import 'package:sakuramedia/features/player/providers/vr_player_preference_provider.dart';
import 'package:sakuramedia/l10n/app_localizations.dart';
import 'package:sakuramedia/theme.dart';
import 'package:sakuramedia/widgets/base/interaction/app_interactive_surface.dart';

/// 弹出「播放模式 / 控制方式 / 显示方式」面板。
///
/// 返回用户选中的播放模式；用户直接关闭面板则返回 null（调用方保持原状）。
/// 面板里勾选的控制方式与显示方式直接写入偏好，不需要调用方再处理。
Future<VrPlaybackMode?> showVrPlaybackSheet(BuildContext context) {
  return showModalBottomSheet<VrPlaybackMode>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (BuildContext context) => const _VrPlaybackSheet(),
  );
}

class _VrPlaybackSheet extends ConsumerWidget {
  const _VrPlaybackSheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final colors = context.appColors;
    final spacing = context.appSpacing;
    final radius = context.appRadius;
    final preference =
        ref.watch(vrPlayerPreferenceProvider).asData?.value ??
        const VrPlayerPreference();
    final notifier = ref.read(vrPlayerPreferenceProvider.notifier);

    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.78,
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.surfaceElevated,
          borderRadius: BorderRadius.vertical(top: Radius.circular(radius.lg)),
        ),
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              spacing.lg,
              spacing.sm,
              spacing.lg,
              spacing.lg,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Center(
                  child: Container(
                    width: spacing.xxl + spacing.xs,
                    height: spacing.xs,
                    decoration: BoxDecoration(
                      color: colors.borderStrong,
                      borderRadius: radius.xsBorder,
                    ),
                  ),
                ),
                SizedBox(height: spacing.md),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        l10n.vrPlayerPlaybackMode,
                        style: context.appText.subtitle,
                      ),
                    ),
                    AppInteractiveSurface(
                      onTap: () => Navigator.of(context).pop(),
                      child: Padding(
                        padding: EdgeInsets.all(spacing.xs),
                        child: Icon(
                          Icons.close_rounded,
                          size: context.appComponentTokens.iconSizeMd,
                          color: context.appTextPalette.secondary,
                        ),
                      ),
                    ),
                  ],
                ),
                SizedBox(height: spacing.xs),
                for (final VrPlaybackMode mode in VrPlaybackMode.values)
                  _VrSheetOptionRow(
                    label: vrPlaybackModeLabel(l10n, mode),
                    selected: preference.mode == mode,
                    onTap: () {
                      notifier.selectMode(mode);
                      Navigator.of(context).pop(mode);
                    },
                  ),
                SizedBox(height: spacing.sm),
                _VrSheetSectionTitle(label: l10n.vrPlayerControlMode),
                for (final VrPlaybackControlMode mode
                    in VrPlaybackControlMode.values)
                  _VrSheetOptionRow(
                    label: vrPlaybackControlModeLabel(l10n, mode),
                    selected: preference.controlMode == mode,
                    onTap: () => notifier.selectControlMode(mode),
                  ),
                const SizedBox(height: 8),
                _VrSheetSectionTitle(label: l10n.vrPlayerStereoDisplay),
                for (final VrStereoDisplay display in VrStereoDisplay.values)
                  _VrSheetOptionRow(
                    label: vrStereoDisplayLabel(l10n, display),
                    selected: preference.stereoDisplay == display,
                    onTap: () => notifier.selectStereoDisplay(display),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _VrSheetSectionTitle extends StatelessWidget {
  const _VrSheetSectionTitle({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        context.appSpacing.xs,
        context.appSpacing.sm,
        context.appSpacing.xs,
        context.appSpacing.xs,
      ),
      child: Text(
        label,
        style: context.appText.captionMuted,
      ),
    );
  }
}

class _VrSheetOptionRow extends StatelessWidget {
  const _VrSheetOptionRow({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return AppInteractiveSurface(
      onTap: onTap,
      child: SizedBox(
        height: context.appOverlayTokens.menuItemHeight,
        child: Row(
          children: <Widget>[
            Expanded(
              child: Text(
                label,
                style: selected
                    ? context.appText.bodyBold.copyWith(
                        color: context.appTextPalette.accent,
                      )
                    : context.appText.body,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            SizedBox(
              width: context.appOverlayTokens.controlCheckSlotWidth,
              child: selected
                  ? Icon(
                      Icons.check_rounded,
                      size: context.appOverlayTokens.controlCheckIconSize,
                      color: context.appTextPalette.accent,
                    )
                  : null,
            ),
          ],
        ),
      ),
    );
  }
}
