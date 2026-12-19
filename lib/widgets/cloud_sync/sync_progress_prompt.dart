import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../services/cloud_sync/cloud_sync_engine.dart';
import '../../services/cloud_sync/cloud_sync_models.dart';
import '../../services/cloud_sync/remote_progress_advisor.dart';

/// Displays a confirmation dialog (touch + Android TV D-Pad friendly) asking
/// whether to jump to the newer progress synced from another device.
///
/// Returns `true` if the user chose "跳转到云端进度", `false` if "保留本机进度".
Future<bool> showSyncProgressPromptDialog(
  BuildContext context, {
  required RemoteProgressConflict conflict,
}) async {
  final remoteDesc = RemoteProgressAdvisor.describeProgress(conflict.remoteEntry);
  final localDesc = RemoteProgressAdvisor.describeProgress(conflict.localEntry);
  final relativeTime = _formatRelativeTime(conflict.remoteServerTime);
  final deviceLabel = conflict.remoteDeviceName.isNotEmpty
      ? conflict.remoteDeviceName
      : '其他设备';

  final result = await showDialog<bool>(
    context: context,
    barrierDismissible: true,
    builder: (dialogContext) {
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
