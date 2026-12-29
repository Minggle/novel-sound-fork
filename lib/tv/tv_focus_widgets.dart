import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../services/api_client.dart';

/// 电视端深色影院色板：高对比度、远距离易读、焦点高亮一目了然。
class TvPalette {
  TvPalette._();

  static const Color bg = Color(0xFF0E1118);
  static const Color railBg = Color(0xFF141824);
  static const Color surface = Color(0xFF1B2130);
  static const Color surfaceElevated = Color(0xFF232B3E);
  static const Color border = Color(0xFF2E3850);
  static const Color accent = Color(0xFFFF6B35);
  static const Color accentSoft = Color(0x33FF6B35);
  static const Color focusGlow = Color(0x99FF6B35);
  static const Color textPrimary = Color(0xFFF5F7FA);
  static const Color textSecondary = Color(0xFFA6B0C3);
  static const Color textMuted = Color(0xFF6E7A91);
  static const Color badgeDrama = Color(0xFFE85D2A);
  static const Color badgeManju = Color(0xFF6B5CE7);
}

/// 遥控器确认键映射（支持 OK / Center / Enter / NumpadEnter / Space / Gamepad A）。
const Map<ShortcutActivator, Intent> tvActivateShortcuts = {
  SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
  SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
  SingleActivator(LogicalKeyboardKey.numpadEnter): ActivateIntent(),
  SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
  SingleActivator(LogicalKeyboardKey.gameButtonA): ActivateIntent(),
};

/// 通用电视遥控可聚焦容器：
/// - 获焦时高亮描边 + 外发光 + 平滑轻微放大；
/// - 自动将获焦卡片滚动至视口合适位置；
/// - 同时兼容遥控器确认键与鼠标/触控点击。
class TvFocusable extends StatefulWidget {
  const TvFocusable({
    super.key,
    required this.onActivate,
    required this.builder,
    this.focusNode,
    this.autofocus = false,
    this.onFocusChange,
    this.onKeyEvent,
    this.borderRadius = const BorderRadius.all(Radius.circular(14)),
    this.focusScale = 1.045,
    this.focusBorderColor = TvPalette.accent,
    this.focusBorderWidth = 3.0,
    this.ensureVisible = true,
    this.alignment = 0.45,
    this.canRequestFocus = true,
    this.debugLabel,
  });

  final VoidCallback? onActivate;
  final Widget Function(BuildContext context, bool focused) builder;
  final FocusNode? focusNode;
  final bool autofocus;
  final ValueChanged<bool>? onFocusChange;
  final FocusOnKeyEventCallback? onKeyEvent;
  final BorderRadius borderRadius;
  final double focusScale;
  final Color focusBorderColor;
  final double focusBorderWidth;
  final bool ensureVisible;
  final double alignment;
  final bool canRequestFocus;
  final String? debugLabel;

  @override
  State<TvFocusable> createState() => _TvFocusableState();
}

class _TvFocusableState extends State<TvFocusable> {
  bool _focused = false;

  void _handleFocusChange(bool focused) {
    if (_focused != focused) {
      setState(() => _focused = focused);
    }
    if (focused && widget.ensureVisible) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        Scrollable.ensureVisible(
          context,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          alignment: widget.alignment,
          alignmentPolicy: ScrollPositionAlignmentPolicy.explicit,
        );
      });
    }
    widget.onFocusChange?.call(focused);
  }

  @override
  Widget build(BuildContext context) {
    return Shortcuts(
      shortcuts: tvActivateShortcuts,
      child: Actions(
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onActivate?.call();
              return null;
            },
          ),
        },
        child: Focus(
          focusNode: widget.focusNode,
          debugLabel: widget.debugLabel,
          autofocus: widget.autofocus,
          canRequestFocus: widget.canRequestFocus,
          onFocusChange: _handleFocusChange,
          onKeyEvent: widget.onKeyEvent,
          child: GestureDetector(
            onTap: widget.onActivate,
            child: AnimatedScale(
              scale: _focused ? widget.focusScale : 1.0,
              duration: const Duration(milliseconds: 130),
              curve: Curves.easeOutCubic,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 130),
                decoration: BoxDecoration(
                  borderRadius: widget.borderRadius,
                  border: Border.all(
                    color: _focused
                        ? widget.focusBorderColor
                        : Colors.transparent,
                    width: widget.focusBorderWidth,
                  ),
                  boxShadow: _focused
                      ? [
                          BoxShadow(
                            color: TvPalette.focusGlow,
                            blurRadius: 20,
                            spreadRadius: 1,
                          ),
                        ]
                      : null,
                ),
                child: widget.builder(context, _focused),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 电视端大号操作按钮。
class TvActionButton extends StatelessWidget {
  const TvActionButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.primary = false,
    this.selected = false,
    this.autofocus = false,
    this.focusNode,
    this.compact = false,
    this.onFocusChange,
    this.onKeyEvent,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final bool primary;
  final bool selected;
  final bool autofocus;
  final FocusNode? focusNode;
  final bool compact;
  final ValueChanged<bool>? onFocusChange;
  final FocusOnKeyEventCallback? onKeyEvent;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    return Opacity(
      opacity: enabled ? 1.0 : 0.45,
      child: TvFocusable(
        focusNode: focusNode,
        autofocus: autofocus,
        canRequestFocus: enabled,
        onActivate: onPressed,
        onFocusChange: onFocusChange,
        onKeyEvent: onKeyEvent,
        focusScale: 1.04,
        borderRadius: BorderRadius.circular(12),
        builder: (context, focused) {
          final bg = primary
              ? TvPalette.accent
              : (selected
                    ? TvPalette.accentSoft
                    : (focused
                          ? TvPalette.surfaceElevated
                          : TvPalette.surface));
          final fg = primary
              ? Colors.white
              : (selected || focused
                    ? TvPalette.textPrimary
                    : TvPalette.textSecondary);
          return Container(
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 16 : 22,
              vertical: compact ? 10 : 14,
            ),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: selected && !focused
                    ? TvPalette.accent.withValues(alpha: 0.7)
                    : TvPalette.border,
                width: 1,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (icon != null) ...[
                  Icon(icon, size: compact ? 18 : 22, color: fg),
                  const SizedBox(width: 8),
                ],
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: fg,
                      fontSize: compact ? 15 : 17,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// 电视端短剧 / 漫剧大海报卡片。
class TvPosterCard extends StatelessWidget {
  const TvPosterCard({
    super.key,
    required this.title,
    required this.coverUrl,
    required this.onTap,
    this.subtitle,
    this.badge,
    this.isManju = false,
    this.autofocus = false,
    this.focusNode,
    this.onFocusChange,
    this.onKeyEvent,
  });

  final String title;
  final String coverUrl;
  final VoidCallback onTap;
  final String? subtitle;
  final String? badge;
  final bool isManju;
  final bool autofocus;
  final FocusNode? focusNode;
  final ValueChanged<bool>? onFocusChange;
  final FocusOnKeyEventCallback? onKeyEvent;

  @override
  Widget build(BuildContext context) {
    final resolvedCover = coverUrl.isEmpty
        ? ''
        : ApiClient.instance.absoluteUrl(coverUrl);
    return TvFocusable(
      focusNode: focusNode,
      debugLabel: 'tv-poster-card',
      autofocus: autofocus,
      onActivate: onTap,
      onFocusChange: onFocusChange,
      onKeyEvent: onKeyEvent,
      borderRadius: BorderRadius.circular(16),
      focusScale: 1.05,
      builder: (context, focused) {
        return ClipRRect(
          borderRadius: BorderRadius.circular(13),
          child: Container(
            color: TvPalette.surface,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (resolvedCover.isNotEmpty)
                        CachedNetworkImage(
                          imageUrl: resolvedCover,
                          fit: BoxFit.cover,
                          memCacheWidth: 360,
                          errorWidget: (_, _, _) => _placeholder(),
                          placeholder: (_, _) => _placeholder(),
                        )
                      else
                        _placeholder(),
                      // 底部柔和渐变，提高文字与角标对比度
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        height: 56,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                Colors.transparent,
                                Colors.black.withValues(alpha: 0.78),
                              ],
                            ),
                          ),
                        ),
                      ),
                      if (badge != null && badge!.isNotEmpty)
                        Positioned(
                          top: 8,
                          left: 8,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: isManju
                                  ? TvPalette.badgeManju
                                  : TvPalette.badgeDrama,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              badge!,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                Container(
                  color: focused
                      ? TvPalette.surfaceElevated
                      : TvPalette.surface,
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title.isEmpty ? '未命名剧集' : title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: TvPalette.textPrimary,
                          fontSize: 16,
                          fontWeight: focused
                              ? FontWeight.w700
                              : FontWeight.w600,
                        ),
                      ),
                      if (subtitle != null && subtitle!.isNotEmpty) ...[
                        const SizedBox(height: 3),
                        Text(
                          subtitle!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: TvPalette.textSecondary,
                            fontSize: 13,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _placeholder() {
    return Container(
      color: TvPalette.surfaceElevated,
      alignment: Alignment.center,
      child: const Icon(
        Icons.movie_outlined,
        size: 40,
        color: TvPalette.textMuted,
      ),
    );
  }
}
