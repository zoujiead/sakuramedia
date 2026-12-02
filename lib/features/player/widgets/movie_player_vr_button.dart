import 'package:material_ui/material_ui.dart';
import 'package:sakuramedia/features/player/widgets/movie_player_menu_widgets.dart';
import 'package:sakuramedia/l10n/app_localizations.dart';

/// 播放器顶栏的 VR 球面播放入口（仅 iOS 出现）。
///
/// 用文字按钮而不是图标：顶栏已有的文字控件样式能直接复用，也不必为一个
/// 入口再引一套图标语汇。
class MoviePlayerVrButton extends StatelessWidget {
  const MoviePlayerVrButton({super.key, required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: AppLocalizations.of(context).vrPlayerEnter,
      child: MoviePlayerControlTextButton(
        key: const Key('movie-player-vr-button'),
        label: 'VR',
        active: false,
        onTap: onPressed,
      ),
    );
  }
}
