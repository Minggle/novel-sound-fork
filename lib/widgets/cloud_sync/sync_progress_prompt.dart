import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/cloud_sync/cloud_sync_engine.dart';
import '../../services/cloud_sync/cloud_sync_models.dart';
import '../../services/cloud_sync/remote_progress_advisor.dart';
import '../../services/tv_mode.dart';
import '../../tv/tv_focus_widgets.dart';

/// Displays a confirmation dialog asking whether to jump to the newer progress
/// synced from another device.
///
/// On Android TV, renders a high-contrast [TvPalette] dialog with vertically
/// stacked [TvActionButton]s so Up/Down/Left/Right D-Pad keys and Select/Enter
/// work reliably from the couch.
///
/// Returns `true` if the user chose "跳转到云端进度", `false` if "保留本机进度".
Future<bool> showSyncProgressPromptDialog(
  BuildContext context, {
  required RemoteProgressConflict conflict,
  bool? forceTvLayout,
}) async {
  final isTv = forceTvLayout ?? TvModeService.instance.isTvMode.value;
  final remoteDesc = RemoteProgressAdvisor.describeProgress(
    conflict.remoteEntry,
  );
  final localDesc = RemoteProgressAdvisor.describeProgress(conflict.localEntry);
  final relativeTime = _formatRelativeTime(conflict.remoteServerTime);
  final deviceLabel = conflict.remoteDeviceName.isNotEmpty
      ? conflict.remoteDeviceName
      : '其他设备';

  final result = await showDialog<bool>(
    context: context,
    barrierDismissible: true,
    builder: (dialogContext) {
      if (isTv) {
        return _TvSyncProgressDialog(
          deviceLabel: deviceLabel,
          relativeTime: relativeTime,
          remoteDesc: remoteDesc,
          localDesc: localDesc,
        );
      }
      final theme = Theme.of(dialogContext);
      final cs = theme.colorScheme;
      return AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: Row(
          children: [
            Icon(LucideIcons.cloud_download, color: cs.primary, size: 22),
            const SizedBox(width: 10),
            const Expanded(
              child: Text(
                '发现云端最新进度',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '来自设备「$deviceLabel」 · $relativeTime',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 14),
              _progressTile(
                context: dialogContext,
                label: '云端进度',
                value: remoteDesc,
                highlight: true,
              ),
              const SizedBox(height: 8),
              _progressTile(
                context: dialogContext,
                label: '本机进度',
                value: localDesc,
                highlight: false,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('保留本机进度'),
          ),
          FilledButton.icon(
            autofocus: true,
            onPressed: () => Navigator.of(dialogContext).pop(true),
            icon: const Icon(LucideIcons.arrow_right, size: 16),
            label: const Text('跳转到云端进度'),
          ),
        ],
      );
    },
  );
  return result == true;
}

class _TvSyncProgressDialog extends StatefulWidget {
  const _TvSyncProgressDialog({
    required this.deviceLabel,
    required this.relativeTime,
    required this.remoteDesc,
    required this.localDesc,
  });

  final String deviceLabel;
  final String relativeTime;
  final String remoteDesc;
  final String localDesc;

  @override
  State<_TvSyncProgressDialog> createState() => _TvSyncProgressDialogState();
}

class _TvSyncProgressDialogState extends State<_TvSyncProgressDialog> {
  final FocusNode _jumpFocus = FocusNode(debugLabel: 'tv-sync-jump');
  final FocusNode _keepFocus = FocusNode(debugLabel: 'tv-sync-keep');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _jumpFocus.requestFocus();
    });
  }

  @override
  void dispose() {
    _jumpFocus.dispose();
    _keepFocus.dispose();
    super.dispose();
  }

  KeyEventResult _handleKey(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.arrowRight) {
      if (_jumpFocus.hasFocus) {
        _keepFocus.requestFocus();
      } else {
        _jumpFocus.requestFocus();
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowLeft) {
      if (_keepFocus.hasFocus) {
        _jumpFocus.requestFocus();
      } else {
        _keepFocus.requestFocus();
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: TvPalette.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: const BorderSide(color: TvPalette.border, width: 1.5),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: Focus(
          onKeyEvent: _handleKey,
          child: Padding(
            padding: const EdgeInsets.all(26),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Row(
                  children: [
                    Icon(
                      LucideIcons.cloud_download,
                      color: TvPalette.accent,
                      size: 26,
                    ),
                    SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        '发现云端最新进度',
                        style: TextStyle(
                          color: TvPalette.textPrimary,
                          fontSize: 22,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  '来自设备「${widget.deviceLabel}」 · ${widget.relativeTime}',
                  style: const TextStyle(
                    color: TvPalette.textSecondary,
                    fontSize: 15,
                  ),
                ),
                const SizedBox(height: 16),
                _tvProgressCard(
                  label: '云端进度',
                  value: widget.remoteDesc,
                  highlight: true,
                ),
                const SizedBox(height: 10),
                _tvProgressCard(
                  label: '本机进度',
                  value: widget.localDesc,
                  highlight: false,
                ),
                const SizedBox(height: 22),
                TvActionButton(
                  focusNode: _jumpFocus,
                  autofocus: true,
                  primary: true,
                  icon: LucideIcons.arrow_right,
                  label: '跳转到云端进度',
                  onPressed: () => Navigator.of(context).pop(true),
                ),
                const SizedBox(height: 12),
                TvActionButton(
                  focusNode: _keepFocus,
                  icon: LucideIcons.x,
                  label: '保留本机进度',
                  onPressed: () => Navigator.of(context).pop(false),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _tvProgressCard({
    required String label,
    required String value,
    required bool highlight,
  }) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: highlight ? TvPalette.accentSoft : TvPalette.surfaceElevated,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: highlight ? TvPalette.accent : TvPalette.border,
          width: highlight ? 1.5 : 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: highlight ? TvPalette.accent : TvPalette.textSecondary,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            style: const TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w700,
              color: TvPalette.textPrimary,
            ),
          ),
        ],
      ),
    );
  }
}

Widget _progressTile({
  required BuildContext context,
  required String label,
  required String value,
  required bool highlight,
}) {
  final cs = Theme.of(context).colorScheme;
  return Container(
    width: double.infinity,
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
    decoration: BoxDecoration(
      color: highlight
          ? cs.primaryContainer.withValues(alpha: 0.45)
          : cs.surfaceContainerHighest.withValues(alpha: 0.5),
      borderRadius: BorderRadius.circular(12),
      border: Border.all(
        color: highlight
            ? cs.primary.withValues(alpha: 0.35)
            : cs.outlineVariant.withValues(alpha: 0.5),
      ),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: highlight ? cs.primary : cs.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 3),
        Text(
          value,
          style: TextStyle(
            fontSize: 15,
            fontWeight: highlight ? FontWeight.w700 : FontWeight.w500,
            color: cs.onSurface,
          ),
        ),
      ],
    ),
  );
}

String _formatRelativeTime(int serverTimeMs) {
  if (serverTimeMs <= 0) return '刚刚';
  final diff = DateTime.now().difference(
    DateTime.fromMillisecondsSinceEpoch(serverTimeMs),
  );
  if (diff.inSeconds < 60) return '刚刚';
  if (diff.inMinutes < 60) return '${diff.inMinutes} 分钟前';
  if (diff.inHours < 24) return '${diff.inHours} 小时前';
  if (diff.inDays < 30) return '${diff.inDays} 天前';
  final dt = DateTime.fromMillisecondsSinceEpoch(serverTimeMs);
  return '${dt.month}月${dt.day}日';
}

/// Reusable lifecycle helper that attaches to Reader / Player / Audio / Comic
/// pages with minimal upstream code edits (just 2-3 lines per page).
class SyncProgressPromptWatcher {
  SyncProgressPromptWatcher({
    required this.kind,
    required this.contentId,
    this.source,
    required this.contextProvider,
    required this.onJump,
    this.onBeforePrompt,
    this.onAfterPrompt,
  });

  final String kind;
  final String contentId;
  final String? source;
  final BuildContext? Function() contextProvider;
  final Future<void> Function(Map<String, dynamic> remoteEntry) onJump;
  final VoidCallback? onBeforePrompt;
  final VoidCallback? onAfterPrompt;

  bool _disposed = false;
  bool _prompting = false;
  String? _lastPromptedSignature;

  void start() {
    RemoteProgressAdvisor.instance.addListener(_check);
    if (CloudSyncEngine.instance.enabled) {
      unawaited(CloudSyncEngine.instance.pullLatestForOpenMedia());
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _check());
  }

  void dispose() {
    _disposed = true;
    RemoteProgressAdvisor.instance.removeListener(_check);
    CloudSyncEngine.instance.notifyPlaybackOrReadingExited();
  }

  void _check() {
    if (_disposed || _prompting) return;
    final ctx = contextProvider();
    if (ctx == null || !ctx.mounted) return;
    final conflict = RemoteProgressAdvisor.instance.findFor(
      kind: kind,
      contentId: contentId,
      source: source,
    );
    if (conflict == null) return;
    final sig = '${conflict.entityKey}:${conflict.remoteServerTime}';
    if (_lastPromptedSignature == sig) return;
    _lastPromptedSignature = sig;
    unawaited(_present(ctx, conflict));
  }

  Future<void> _present(
    BuildContext context,
    RemoteProgressConflict conflict,
  ) async {
    _prompting = true;
    onBeforePrompt?.call();
    try {
      if (!context.mounted || _disposed) return;
      final jump = await showSyncProgressPromptDialog(
        context,
        conflict: conflict,
      );
      if (_disposed) return;
      if (jump) {
        await CloudSyncEngine.instance.acceptRemoteProgress(conflict);
        if (!_disposed) {
          await onJump(conflict.remoteEntry);
        }
      } else {
        await CloudSyncEngine.instance.keepLocalProgress(conflict);
      }
    } finally {
      _prompting = false;
      onAfterPrompt?.call();
    }
  }
}
