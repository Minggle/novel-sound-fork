import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:hive_ce/hive.dart';

import '../backup_snapshot_store.dart';
import '../legado_source_store.dart';
import '../library_store.dart';
import '../reader_bookmark_store.dart';
import '../reader_underline_store.dart';
import '../shelf_group_store.dart';
import '../shelf_store.dart';
import '../text_replacement_store.dart';
import '../tv_mode.dart';
import 'cloud_sync_client.dart';
import 'cloud_sync_collector.dart';
import 'cloud_sync_models.dart';
import 'remote_progress_advisor.dart';

/// Personal Cloudflare Workers + D1 incremental sync coordinator.
///
/// Designed to sit cleanly beside upstream stores with minimal invasion:
/// - Offline-first: local writes never block on network.
/// - Delta sync: tracks per-entity SHA-256 baseline hashes so each push only
///   uploads changed/deleted entities (typically 1-2 JSON records).
/// - Lifecycle aware: pulls on app start & resume; debounces pushes during
///   reading/playback; flushes immediately on page exit / app pause.
class CloudSyncEngine extends ChangeNotifier with WidgetsBindingObserver {
  CloudSyncEngine._();
  static final CloudSyncEngine instance = CloudSyncEngine._();

  static const _boxName = 'cloud_sync_v1';
  static const _tokenKey = 'fqapp.cloud_sync.token.v1';
  static const _configKey = 'config';
  static const _cursorKey = 'last_revision';
  static const _baselineKey = 'baseline_hashes';
  static const _lastSyncAtKey = 'last_sync_at';

  static const _secrets = FlutterSecureStorage();

  Box<dynamic>? _box;
  bool _ready = false;
  bool _busy = false;
  bool _stopping = false;
  bool _applyingRemote = false;
  Future<void>? _initializing;
  Future<void>? _running;
  Timer? _debounceTimer;
  Timer? _retryTimer;
  int _failures = 0;

  CloudSyncConfig _config = const CloudSyncConfig();
  int _lastRevision = 0;
  DateTime? _lastSuccess;
  String _status = '未配置私有云同步';
  Map<String, String> _baselineHashes = {};
  CloudSyncStatusSnapshot? _lastServerStatus;

  StreamSubscription<BoxEvent>? _historySub;

  CloudSyncConfig get config => _config;
  bool get ready => _ready;
  bool get enabled => _config.enabled && _config.isConfigured;
  bool get busy => _busy;
  int get lastRevision => _lastRevision;
  DateTime? get lastSuccess => _lastSuccess;
  String get status => _status;
  CloudSyncStatusSnapshot? get lastServerStatus => _lastServerStatus;

  static String _newDeviceId() => List.generate(
    16,
    (_) => Random.secure().nextInt(256),
  ).map((v) => v.toRadixString(16).padLeft(2, '0')).join();

  static String defaultDeviceName() {
    if (kIsWeb) return 'Web 浏览器';
    if (Platform.isIOS) return 'iPhone';
    if (Platform.isAndroid) {
      return TvModeService.instance.isTvMode.value ? 'Android TV' : 'Android 手机';
    }
    if (Platform.isMacOS) return 'Mac';
    if (Platform.isWindows) return 'Windows 电脑';
    if (Platform.isLinux) return 'Linux 电脑';
    return '我的设备';
  }

  static String currentPlatformTag() {
    if (kIsWeb) return 'web';
    if (Platform.isIOS) return 'ios';
    if (Platform.isAndroid) {
      return TvModeService.instance.isTvMode.value ? 'android_tv' : 'android';
    }
    if (Platform.isMacOS) return 'macos';
    if (Platform.isWindows) return 'windows';
    if (Platform.isLinux) return 'linux';
    return 'unknown';
  }

  Future<void> initialize() {
    if (_ready) return Future.value();
    final active = _initializing;
    if (active != null) return active;
    late final Future<void> task;
    task = _initialize().whenComplete(() {
      if (identical(_initializing, task)) _initializing = null;
    });
    _initializing = task;
    return task;
  }

  Future<void> _initialize() async {
    try {
      _box ??= await Hive.openBox<dynamic>(_boxName);
      String token = '';
      try {
        token = (await _secrets.read(key: _tokenKey)) ?? '';
      } catch (_) {
        // Fallback for headless test environments without keychain.
        token = _box?.get('fallback_token')?.toString() ?? '';
      }

      final rawCfg = _box!.get(_configKey);
      if (rawCfg is Map) {
        _config = CloudSyncConfig.fromJson(rawCfg, token: token);
      }
      if (_config.deviceId.isEmpty) {
        _config = _config.copyWith(
          deviceId: _newDeviceId(),
          deviceName: _config.deviceName.isEmpty
              ? defaultDeviceName()
              : _config.deviceName,
        );
        await _persistConfig();
      }

      _lastRevision = (_box!.get(_cursorKey) as num?)?.toInt() ?? 0;
      final lastMs = (_box!.get(_lastSyncAtKey) as num?)?.toInt();
      _lastSuccess = lastMs != null
          ? DateTime.fromMillisecondsSinceEpoch(lastMs)
          : null;

      final rawBaseline = _box!.get(_baselineKey);
      if (rawBaseline is Map) {
        _baselineHashes = {
          for (final e in rawBaseline.entries)
            e.key.toString(): e.value.toString(),
        };
      }

      _attachListeners();
      if (enabled) {
        LibraryStore.instance.keepHistoryForSync = true;
        _status = '已启用私有云同步';
      } else {
        _status = _config.isConfigured ? '已暂停私有云同步' : '未配置私有云同步';
      }
      _ready = true;
      notifyListeners();

      if (enabled) {
        unawaited(syncNow());
      }
    } catch (error) {
      _ready = false;
      _status = '私有云同步初始化失败：$error';
      notifyListeners();
    }
  }

  void _attachListeners() {
    if (LibraryStore.instance.isInitialized) {
      _historySub?.cancel();
      _historySub = LibraryStore.instance.historyChanges.listen((_) {
        _onLocalMutation(debounceSeconds: 20);
      });
      LibraryStore.instance.watchedListenable.addListener(_onFastMutation);
      LibraryStore.instance.readTimeListenable.addListener(_onSlowMutation);
    }
    ShelfStore.instance.listenable.addListener(_onFastMutation);
    ShelfGroupStore.instance.listenable.addListener(_onFastMutation);
    ReaderBookmarkStore.instance.changes.addListener(_onFastMutation);
    ReaderUnderlineStore.instance.changes.addListener(_onFastMutation);
    TextReplacementStore.instance.changes.addListener(_onFastMutation);
    LegadoSourceStore.instance.addListener(_onFastMutation);
    WidgetsBinding.instance.addObserver(this);
  }

  void _onFastMutation() => _onLocalMutation(debounceSeconds: 5);
  void _onSlowMutation() => _onLocalMutation(debounceSeconds: 25);

  void _onLocalMutation({required int debounceSeconds}) {
    if (!enabled || !_ready || _stopping || _applyingRemote) return;
    _debounceTimer?.cancel();
    _debounceTimer = Timer(Duration(seconds: debounceSeconds), () {
      unawaited(syncNow());
    });
  }

  /// Called when exiting a reader/player page to flush latest progress right away.
  void notifyPlaybackOrReadingExited() {
    if (!enabled || !_ready || _stopping) return;
    _debounceTimer?.cancel();
    unawaited(syncNow());
  }

  /// Called when opening a reader/player page to pull latest cross-device progress.
  Future<void> pullLatestForOpenMedia() async {
    if (!enabled || !_ready || _stopping) return;
    await syncNow(pullOnly: true);
  }

  Future<CloudSyncStatusSnapshot> testConnection({
    required String endpoint,
    required String token,
  }) async {
    final client = CloudSyncClient(endpoint: endpoint, token: token);
    try {
      final status = await client.fetchStatus();
      _lastServerStatus = status;
      notifyListeners();
      return status;
    } finally {
      client.close();
    }
  }

  Future<void> saveConfig(CloudSyncConfig next) async {
    if (!_ready) await initialize();
    final endpointChanged =
        next.normalizedEndpoint != _config.normalizedEndpoint;
    final ensured = next.copyWith(
      deviceId: next.deviceId.isNotEmpty
          ? next.deviceId
          : (_config.deviceId.isNotEmpty ? _config.deviceId : _newDeviceId()),
      deviceName: next.deviceName.trim().isNotEmpty
          ? next.deviceName.trim()
          : defaultDeviceName(),
    );
    _config = ensured;
    if (endpointChanged) {
      _lastRevision = 0;
      _baselineHashes = {};
      await _box?.put(_cursorKey, 0);
      await _box?.put(_baselineKey, <String, String>{});
    }
    await _persistConfig();
    if (enabled) {
      LibraryStore.instance.keepHistoryForSync = true;
      _status = '配置已保存，正在同步…';
      notifyListeners();
      await syncNow();
    } else {
      _debounceTimer?.cancel();
      _retryTimer?.cancel();
      _status = _config.isConfigured ? '已暂停私有云同步' : '未配置私有云同步';
      notifyListeners();
    }
  }

  Future<void> _persistConfig() async {
    final box = _box;
    if (box == null) return;
    await box.put(_configKey, _config.toPublicJson());
    try {
      await _secrets.write(key: _tokenKey, value: _config.token);
    } catch (_) {
      await box.put('fallback_token', _config.token);
    }
    await box.flush();
  }

  /// Runs one incremental Pull -> Apply -> Diff -> Push cycle.
  Future<void> syncNow({bool pullOnly = false}) {
    if (!enabled || !_ready || _stopping) return Future.value();
    if (_running != null) return _running!;
    final task = _runSync(pullOnly: pullOnly);
    _running = task;
    return task.whenComplete(() {
      if (identical(_running, task)) _running = null;
    });
  }

  Future<void> _runSync({required bool pullOnly}) async {
    _busy = true;
    _status = pullOnly ? '正在检查云端最新进度…' : '正在增量同步…';
    notifyListeners();
    _retryTimer?.cancel();

    final client = CloudSyncClient(
      endpoint: _config.normalizedEndpoint,
      token: _config.token,
    );

    try {
      // 1. Capture safety rollback snapshot before the very first merge.
      if (_lastRevision == 0 && _baselineHashes.isEmpty) {
        try {
          await BackupSnapshotStore.instance.capture(
            reason: 'Cloudflare云端同步前自动快照',
          );
        } catch (_) {
          // Snapshot store may be unavailable in isolated test runs.
        }
      }

      // 2. Pull all incremental changes since `_lastRevision`.
      var cursor = _lastRevision;
      var pulledCount = 0;
      while (true) {
        final page = await client.pull(since: cursor, limit: 500);
        if (page.records.isNotEmpty) {
          _applyingRemote = true;
          try {
            await CloudSyncCollector.applyRemoteRecords(
              page.records,
              localDeviceId: _config.deviceId,
              applyPreferences: _config.syncPreferences,
            );
          } finally {
            _applyingRemote = false;
          }
          pulledCount += page.records.length;
        }
        cursor = page.nextSince;
        if (!page.hasMore) {
          if (page.latestRevision > cursor) cursor = page.latestRevision;
          break;
        }
      }
      _lastRevision = cursor;

      // 3. Push local delta (unless pullOnly).
      var pushedCount = 0;
      if (!pullOnly) {
        final currentSnapshot = await CloudSyncCollector.captureAll(
          includePreferences: _config.syncPreferences,
        );
        final currentHashes = <String, String>{};
        final changes = <CloudSyncChange>[];
        final nowMs = DateTime.now().millisecondsSinceEpoch;

        for (final nsEntry in currentSnapshot.entries) {
          final ns = nsEntry.key;
          for (final itemEntry in nsEntry.value.entries) {
            final composite = '$ns\x00${itemEntry.key}';
            final hash = sha256
                .convert(utf8.encode(canonicalCloudJson(itemEntry.value)))
                .toString();
            currentHashes[composite] = hash;
            if (_baselineHashes[composite] != hash) {
              changes.add(
                CloudSyncChange(
                  namespace: ns,
                  entityKey: itemEntry.key,
                  payload: itemEntry.value,
                  deleted: false,
                  clientTime: _extractClientTime(itemEntry.value, nowMs),
                ),
              );
            }
          }
        }

        // Deletions: keys present in previous baseline but gone locally.
        for (final oldKey in _baselineHashes.keys) {
          if (currentHashes.containsKey(oldKey)) continue;
          final sep = oldKey.indexOf('\x00');
          if (sep <= 0) continue;
          final ns = oldKey.substring(0, sep);
          final entityKey = oldKey.substring(sep + 1);
          // Do not delete preferences if user merely toggled the switch off.
          if (ns == 'preferences' && !_config.syncPreferences) continue;
          changes.add(
            CloudSyncChange(
              namespace: ns,
              entityKey: entityKey,
              deleted: true,
              clientTime: nowMs,
            ),
          );
        }

        // Batch push (max 500 per request).
        for (var i = 0; i < changes.length; i += 400) {
          final chunk = changes.sublist(
            i,
            min(i + 400, changes.length),
          );
          final pushRes = await client.push(
            deviceId: _config.deviceId,
            deviceName: _config.deviceName,
            platform: currentPlatformTag(),
            changes: chunk,
          );
          if (pushRes.latestRevision > _lastRevision) {
            _lastRevision = pushRes.latestRevision;
          }
          pushedCount += pushRes.accepted;
        }

        _baselineHashes = currentHashes;
        await _box?.put(_baselineKey, _baselineHashes);
      }

      _lastSuccess = DateTime.now();
      _failures = 0;
      await _box?.put(_cursorKey, _lastRevision);
      await _box?.put(_lastSyncAtKey, _lastSuccess!.millisecondsSinceEpoch);
      await _box?.flush();

      if (pulledCount == 0 && pushedCount == 0) {
        _status = '已是最新 (v$_lastRevision)';
      } else {
        _status = '同步完成：拉取 $pulledCount 条，上传 $pushedCount 条 (v$_lastRevision)';
      }
    } catch (error) {
      _failures++;
      _status = error is CloudSyncException
          ? error.message
          : '同步未完成，本机数据已安全保留';
      if (enabled && !_stopping) {
        final backoffSec = min(300, 15 * (1 << min(_failures, 4)));
        _retryTimer = Timer(Duration(seconds: backoffSec), () {
          unawaited(syncNow());
        });
      }
    } finally {
      client.close();
      _busy = false;
      notifyListeners();
    }
  }

  static int _extractClientTime(Map<String, dynamic> payload, int fallback) {
    final candidate =
        payload['time'] ?? payload['addedAt'] ?? payload['createdAt'] ?? payload['at'];
    if (candidate is num && candidate.isFinite && candidate > 0) {
      return candidate.toInt();
    }
    return fallback;
  }

  /// Resolves a cross-device progress conflict in favor of the remote entry.
  Future<void> acceptRemoteProgress(RemoteProgressConflict conflict) async {
    _applyingRemote = true;
    try {
      await LibraryStore.instance.addHistory(conflict.remoteEntry);
      RemoteProgressAdvisor.instance.dismiss(conflict.entityKey);
    } finally {
      _applyingRemote = false;
    }
    unawaited(syncNow());
  }

  /// Resolves a cross-device progress conflict in favor of keeping local progress.
  Future<void> keepLocalProgress(RemoteProgressConflict conflict) async {
    RemoteProgressAdvisor.instance.dismiss(conflict.entityKey);
    // Touch local entry timestamp so next push promotes local progress.
    final updated = Map<String, dynamic>.from(conflict.localEntry)
      ..['time'] = DateTime.now().millisecondsSinceEpoch;
    await LibraryStore.instance.addHistory(updated);
    _onLocalMutation(debounceSeconds: 3);
  }

  Future<void> shutdown() async {
    _stopping = true;
    _debounceTimer?.cancel();
    _retryTimer?.cancel();
    await _historySub?.cancel();
    _historySub = null;
    if (LibraryStore.instance.isInitialized) {
      LibraryStore.instance.watchedListenable.removeListener(_onFastMutation);
      LibraryStore.instance.readTimeListenable.removeListener(_onSlowMutation);
    }
    ShelfStore.instance.listenable.removeListener(_onFastMutation);
    ShelfGroupStore.instance.listenable.removeListener(_onFastMutation);
    ReaderBookmarkStore.instance.changes.removeListener(_onFastMutation);
    ReaderUnderlineStore.instance.changes.removeListener(_onFastMutation);
    TextReplacementStore.instance.changes.removeListener(_onFastMutation);
    LegadoSourceStore.instance.removeListener(_onFastMutation);
    WidgetsBinding.instance.removeObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!enabled || !_ready || _stopping) return;
    if (state == AppLifecycleState.resumed) {
      unawaited(syncNow());
    } else if (state == AppLifecycleState.paused) {
      _debounceTimer?.cancel();
      unawaited(syncNow());
    }
  }
}
