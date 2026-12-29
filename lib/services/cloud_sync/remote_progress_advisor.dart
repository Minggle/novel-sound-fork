import 'package:flutter/foundation.dart';

import 'cloud_sync_models.dart';

/// Tracks pending cross-device reading/playback progress differences so that
/// Reader / Player / Audio / Comic pages can prompt the user with a confirmation
/// dialog ("跳转到云端进度" vs "保留本机进度") instead of silently overwriting.
class RemoteProgressAdvisor extends ChangeNotifier {
  RemoteProgressAdvisor._();
  static final RemoteProgressAdvisor instance = RemoteProgressAdvisor._();

  final Map<String, RemoteProgressConflict> _pending = {};

  /// All unresolved cross-device progress conflicts keyed by normalized entityKey.
  Map<String, RemoteProgressConflict> get pending => Map.unmodifiable(_pending);

  /// Thresholds matching the approved plan:
  /// - Novel (`book`): different chapterId, OR textOffset diff >= 300 chars, OR progress diff >= 0.05.
  /// - Video / Manju / Audio: different episodeId/chapterId, OR position diff >= 15 seconds.
  /// - Manga (`manga`): different chapterId, OR comic-page position diff >= 1 page.
  static bool isSignificantProgressDiff(
    Map<String, dynamic> local,
    Map<String, dynamic> remote,
  ) {
    final kind = (remote['kind'] ?? local['kind'] ?? 'book').toString();
    final localCh = _chapterOrEpisodeKey(local);
    final remoteCh = _chapterOrEpisodeKey(remote);

    if (localCh.isNotEmpty && remoteCh.isNotEmpty && localCh != remoteCh) {
      return true;
    }

    final localEp = (local['episode'] as num?)?.toInt();
    final remoteEp = (remote['episode'] as num?)?.toInt();
    if (localCh.isEmpty &&
        remoteCh.isEmpty &&
        localEp != null &&
        remoteEp != null &&
        localEp != remoteEp) {
      return true;
    }

    if (kind == 'book') {
      final localOffset = (local['textOffset'] as num?)?.toInt();
      final remoteOffset = (remote['textOffset'] as num?)?.toInt();
      if (localOffset != null && remoteOffset != null) {
        if ((remoteOffset - localOffset).abs() >= 300) return true;
      }
      final localProg = (local['progress'] as num?)?.toDouble() ?? 0;
      final remoteProg = (remote['progress'] as num?)?.toDouble() ?? 0;
      if ((remoteProg - localProg).abs() >= 0.05) return true;
      return false;
    }

    if (kind == 'manga') {
      final localPos = (local['position'] as num?)?.toDouble() ?? 0;
      final remotePos = (remote['position'] as num?)?.toDouble() ?? 0;
      return (remotePos - localPos).abs() >= 1.0;
    }

    // video / manju / audio: position is in seconds
    final localSec = (local['position'] as num?)?.toDouble() ?? 0;
    final remoteSec = (remote['position'] as num?)?.toDouble() ?? 0;
    return (remoteSec - localSec).abs() >= 15.0;
  }

  static String _chapterOrEpisodeKey(Map<String, dynamic> entry) {
    final epId = entry['episodeId']?.toString().trim() ?? '';
    if (epId.isNotEmpty) return epId;
    final chId = entry['chapterId']?.toString().trim() ?? '';
    if (chId.isNotEmpty) return chId;
    return '';
  }

  /// Registers a cross-device progress conflict for UI prompting.
  void recordConflict(RemoteProgressConflict conflict) {
    _pending[conflict.entityKey] = conflict;
    notifyListeners();
  }

  /// Looks up a pending conflict for a given media item opened in a reader/player.
  RemoteProgressConflict? findFor({
    required String kind,
    required String contentId,
    String? source,
  }) {
    if (_pending.isEmpty) return null;
    final normalizedContentId = _stripKnownPrefixes(contentId);
    for (final conflict in _pending.values) {
      if (conflict.kind != kind) continue;
      if (conflict.contentId != contentId &&
          conflict.contentId != normalizedContentId) {
        continue;
      }
      if (source != null && source.isNotEmpty && conflict.source != source) {
        continue;
      }
      return conflict;
    }
    return null;
  }

  static String _stripKnownPrefixes(String id) {
    for (final prefix in const [
      'audio:',
      'manga:',
      'shuqi:',
      'video:',
      'manju:',
    ]) {
      if (id.startsWith(prefix)) return id.substring(prefix.length);
    }
    return id;
  }

  /// Removes a resolved conflict after the user clicks "跳转" or "保留本机".
  void dismiss(String entityKey) {
    if (_pending.remove(entityKey) != null) {
      notifyListeners();
    }
  }

  void clearAll() {
    if (_pending.isEmpty) return;
    _pending.clear();
    notifyListeners();
  }

  /// Human-readable progress summary for display inside the prompt dialog.
  static String describeProgress(Map<String, dynamic> entry) {
    final kind = (entry['kind'] ?? 'book').toString();
    final epText = entry['ep']?.toString().trim() ?? '';
    final episodeIndex = (entry['episode'] as num?)?.toInt();

    if (kind == 'video' || kind == 'manju' || kind == 'audio') {
      final sec = (entry['position'] as num?)?.toDouble() ?? 0;
      final timeLabel = _formatSeconds(sec);
      final epLabel = epText.isNotEmpty
          ? epText
          : (episodeIndex != null ? '第 ${episodeIndex + 1} 集' : '当前集');
      return '$epLabel · $timeLabel';
    }

    if (kind == 'manga') {
      final page = ((entry['position'] as num?)?.toDouble() ?? 0).floor() + 1;
      final chLabel = epText.isNotEmpty
          ? epText
          : (episodeIndex != null ? '第 ${episodeIndex + 1} 话' : '当前话');
      return '$chLabel · 第 $page 页';
    }

    final prog = ((entry['progress'] as num?)?.toDouble() ?? 0).clamp(0.0, 1.0);
    final pct = (prog * 100).round();
    final chLabel = epText.isNotEmpty
        ? epText
        : (episodeIndex != null ? '第 ${episodeIndex + 1} 章' : '当前章节');
    return pct > 0 ? '$chLabel · $pct%' : chLabel;
  }

  static String _formatSeconds(double seconds) {
    final total = seconds.isFinite && seconds > 0 ? seconds.round() : 0;
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    final s = total % 60;
    final mm = m.toString().padLeft(2, '0');
    final ss = s.toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
  }
}
