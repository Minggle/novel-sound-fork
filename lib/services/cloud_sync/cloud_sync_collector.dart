import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../models/backup_extras.dart';
import '../../models/legado_book_source.dart';
import '../../models/media_item.dart';
import '../../models/shelf_identity.dart';
import '../../models/text_replacement_rule.dart';
import '../digg_store.dart';
import '../imported_book_store.dart';
import '../legado_source_store.dart';
import '../library_store.dart';
import '../portable_settings_store.dart';
import '../reader_bookmark_store.dart';
import '../reader_underline_store.dart';
import '../search_history_store.dart';
import '../shelf_group_store.dart';
import '../shelf_store.dart';
import '../text_replacement_store.dart';
import 'cloud_sync_models.dart';
import 'remote_progress_advisor.dart';

/// Captures a complete, multi-source normalized snapshot of all syncable local
/// data and applies incoming incremental records back into the local stores.
///
/// Unlike the upstream WebDAV snapshot (which restricts sync to `fanqie` only),
/// this collector covers Fanqie, Shuqi, Legado sources & book metadata, WASM
/// plugins, SHA-256 matched local TXT/EPUB progress, watched episodes, search
/// history, bookmarks/underlines, reading statistics, and optional preferences.
class CloudSyncCollector {
  CloudSyncCollector._();

  static const _legadoSavedBooksKey = 'fq_legado_saved_books_v1';
  static const _searchHistoryKey = 'search_history_v1';
  static const _localSha256Source = 'local_sha256';

  static String _hash(String raw) =>
      sha256.convert(utf8.encode(raw)).toString();

  static Future<
    ({Map<String, String> localToSha, Map<String, String> shaToLocal})
  >
  _localBookShaIndex() async {
    final localToSha = <String, String>{};
    final shaToLocal = <String, String>{};
    try {
      final books = await ImportedBookStore.instance.books();
      for (final b in books) {
        final sha = b.sourceSha256?.trim() ?? '';
        if (sha.isNotEmpty) {
          localToSha[b.id] = sha;
          shaToLocal[sha] = b.id;
        }
      }
    } catch (_) {
      // Imported book directory may be unavailable in unit tests.
    }
    return (localToSha: localToSha, shaToLocal: shaToLocal);
  }

  /// Normalizes a history record's portable `(namespace, entityKey, payload)`.
  static ({String entityKey, Map<String, dynamic> payload})? _normalizeHistory(
    Map<String, dynamic> raw,
    Map<String, String> localToSha,
  ) {
    final kind = raw['kind']?.toString() ?? 'book';
    final contentId = (raw['contentId'] ?? raw['id'])?.toString() ?? '';
    if (contentId.isEmpty) return null;

    var source = historySource(raw);
    var portableId = contentId;
    if (contentId.startsWith('local_')) {
      final sha = localToSha[contentId];
      if (sha == null || sha.isEmpty) return null;
      source = _localSha256Source;
      portableId = sha;
    }

    final entityKey = '$source/$kind:$portableId';
    final payload = Map<String, dynamic>.from(raw)
      ..['id'] = portableId
      ..['contentId'] = portableId
      ..['kind'] = kind
      ..['source'] = source;

    // Strip device-local cover paths; keep http/https URLs only.
    final cover = payload['cover']?.toString() ?? '';
    if (cover.isNotEmpty &&
        !cover.startsWith('http://') &&
        !cover.startsWith('https://')) {
      payload['cover'] = '';
    }
    return (entityKey: entityKey, payload: payload);
  }

  static String _shelfEntityKey(ShelfRecord record) {
    final item = record.item;
    final id = item.seriesId ?? item.id;
    return '${item.source}/${item.kind}:$id';
  }

  static Map<String, dynamic> _shelfToJson(ShelfRecord record) {
    final item = record.item;
    final cover = item.cover;
    final portableCover =
        (cover.startsWith('http://') || cover.startsWith('https://'))
        ? cover
        : '';
    return {
      'id': item.id,
      'kind': item.kind,
      'source': item.source,
      'title': item.title,
      'cover': portableCover,
      'author': item.author,
      'badge': item.badge,
      'ep': item.ep,
      if (item.intro.isNotEmpty) 'intro': item.intro,
      if (item.categories.isNotEmpty) 'categories': item.categories,
      if (item.creationStatus >= 0) 'creationStatus': item.creationStatus,
      if (item.wordNumber > 0) 'wordNumber': item.wordNumber,
      if (item.seriesId != null) 'seriesId': item.seriesId,
      if (item.episodeId != null) 'episodeId': item.episodeId,
      'addedAt': record.addedAt.millisecondsSinceEpoch,
      if (record.pinnedAt != null && record.pinnedAt! > 0)
        'pinnedAt': record.pinnedAt,
      if (record.note.isNotEmpty) 'note': record.note,
      if (record.editedFields.isNotEmpty)
        'editedFields': (record.editedFields.toList()..sort()),
    };
  }

  static ShelfRecord? _shelfFromJson(Map<String, dynamic> raw) {
    final id = raw['id']?.toString() ?? '';
    if (id.isEmpty) return null;
    final kind = raw['kind']?.toString() ?? 'book';
    final source = raw['source']?.toString().trim();
    final item = MediaItem(
      id: id,
      kind: kind,
      source: (source == null || source.isEmpty)
          ? ShelfIdentity.fanqie
          : source,
      title: raw['title']?.toString() ?? '未知作品',
      cover: raw['cover']?.toString() ?? '',
      author: raw['author']?.toString() ?? '',
      badge: raw['badge']?.toString() ?? '',
      ep: raw['ep']?.toString() ?? '',
      intro: raw['intro']?.toString() ?? '',
      categories: raw['categories'] is List
          ? (raw['categories'] as List).map((e) => e.toString()).toList()
          : const [],
      creationStatus: (raw['creationStatus'] as num?)?.toInt() ?? -1,
      wordNumber: (raw['wordNumber'] as num?)?.toInt() ?? 0,
      seriesId: raw['seriesId']?.toString(),
      episodeId: raw['episodeId']?.toString(),
    );
    final addedAtMs = (raw['addedAt'] as num?)?.toInt() ?? 0;
    final pinnedAt = (raw['pinnedAt'] as num?)?.toInt();
    final edited = raw['editedFields'] is List
        ? (raw['editedFields'] as List)
              .map((e) => e.toString())
              .where(ShelfRecord.editableFields.contains)
              .toSet()
        : const <String>{};
    return ShelfRecord(
      item: item,
      addedAt: DateTime.fromMillisecondsSinceEpoch(addedAtMs),
      pinnedAt: (pinnedAt != null && pinnedAt > 0) ? pinnedAt : null,
      note: raw['note']?.toString() ?? '',
      editedFields: edited,
    );
  }

  /// Captures every syncable local entity mapped as `namespace -> { entityKey -> payload }`.
  static Future<Map<String, Map<String, Map<String, dynamic>>>> captureAll({
    required bool includePreferences,
  }) async {
    final out = <String, Map<String, Map<String, dynamic>>>{
      'history': {},
      'watched': {},
      'shelf': {},
      'shelf_groups': {},
      'reader_marks': {},
      'read_time': {},
      'legado_sources': {},
      'legado_books': {},
      'search_history': {},
      'digg': {},
      'text_replacements': {},
      if (includePreferences) 'preferences': {},
    };

    final shaIndex = await _localBookShaIndex();

    // 1. History & Watched Episodes
    if (LibraryStore.instance.isInitialized) {
      final snap = await LibraryStore.instance.backupSnapshot();
      for (final entry in snap.history) {
        final norm = _normalizeHistory(entry, shaIndex.localToSha);
        if (norm != null) {
          out['history']![norm.entityKey] = norm.payload;
        }
      }
      for (final w in snap.watched.entries) {
        if (w.key.startsWith('local_') || w.value.isEmpty) continue;
        out['watched']![w.key] = {'id': w.key, 'episodes': w.value};
      }

      // 2. Reading statistics (per media id + day)
      final rtDays = LibraryStore.instance.readTimeSnapshot();
      final rtKinds = LibraryStore.instance.readTimeKindSnapshot();
      for (final entry in rtDays.entries) {
        var mediaKey = entry.key;
        if (mediaKey.startsWith('local_')) {
          final sha = shaIndex.localToSha[mediaKey];
          if (sha == null) continue;
          mediaKey = '$_localSha256Source:$sha';
        }
        final kind = rtKinds[entry.key] ?? '';
        for (final dayEntry in entry.value.entries) {
          if (!dayEntry.value.isFinite || dayEntry.value <= 0) continue;
          out['read_time']!['$mediaKey|${dayEntry.key}'] = {
            'mediaKey': mediaKey,
            'day': dayEntry.key,
            'seconds': dayEntry.value,
            if (kind.isNotEmpty) 'kind': kind,
          };
        }
      }
    }

    // 3. Shelf (ALL sources including fanqie, shuqi, legado, wasm plugins)
    if (ShelfStore.instance.isReady) {
      for (final record in ShelfStore.instance.records()) {
        final id = record.item.seriesId ?? record.item.id;
        if (id.startsWith('local_')) continue;
        out['shelf']![_shelfEntityKey(record)] = _shelfToJson(record);
      }
    }

    // 4. Shelf groups
    if (ShelfGroupStore.instance.isReady) {
      final org = ShelfGroupStore.instance.backupOrganization();
      final groups = org['groups'];
      if (groups is Map) {
        for (final e in groups.entries) {
          if (e.value is Map) {
            out['shelf_groups']!['gp|${e.key}'] = Map<String, dynamic>.from(
              e.value as Map,
            );
          }
        }
      }
      final assignments = org['assignments'];
      if (assignments is Map) {
        for (final e in assignments.entries) {
          if (e.value is Map) {
            out['shelf_groups']!['ga|${e.key}'] = Map<String, dynamic>.from(
              e.value as Map,
            );
          }
        }
      }
    }

    // 5. Bookmarks & Underlines (including SHA-256 matched local books)
    if (ReaderBookmarkStore.hiveReady) {
      try {
        final bookmarks = await ReaderBookmarkStore.instance.backupSnapshot();
        for (final bm in bookmarks) {
          final map = bm.toMap();
          if (bm.bookId.startsWith('local_')) {
            final sha = shaIndex.localToSha[bm.bookId];
            if (sha == null) continue;
            map['bookId'] = '$_localSha256Source:$sha';
          }
          final key =
              'bm|${_hash(canonicalCloudJson([map['bookId'], bm.chapterId, bm.sourceOffset]))}';
          out['reader_marks']![key] = map;
        }
      } catch (_) {}
    }
    if (ReaderUnderlineStore.hiveReady) {
      try {
        final ul = await ReaderUnderlineStore.instance.backupSnapshot();
        for (final p in ul.paragraphs) {
          final map = p.toMap();
          if (p.bookId.startsWith('local_')) {
            final sha = shaIndex.localToSha[p.bookId];
            if (sha == null) continue;
            map['bookId'] = '$_localSha256Source:$sha';
          }
          final key =
              'up|${_hash(canonicalCloudJson([map['bookId'], p.chapterId, p.paraIndex, p.blockIndex]))}';
          out['reader_marks']![key] = map;
        }
        for (final s in ul.selections) {
          final map = s.toMap();
          if (s.bookId.startsWith('local_')) {
            final sha = shaIndex.localToSha[s.bookId];
            if (sha == null) continue;
            map['bookId'] = '$_localSha256Source:$sha';
          }
          final key =
              'ur|${_hash(canonicalCloudJson([map['bookId'], s.chapterId, s.start, s.end]))}';
          out['reader_marks']![key] = map;
        }
      } catch (_) {}
    }

    // 6. Text replacements
    try {
      await TextReplacementStore.instance.load();
      final tr = TextReplacementStore.instance.snapshot;
      out['text_replacements']!['meta'] = {'enabled': tr.enabled};
      for (final rule in tr.rules) {
        out['text_replacements']!['rule|${rule.id}'] = rule.toJson();
      }
    } catch (_) {}

    // 7. Legado sources & remembered books (excluding cookies/login headers)
    try {
      await LegadoSourceStore.instance.init();
      for (final src in LegadoSourceStore.instance.sources) {
        out['legado_sources']![_hash(src.bookSourceUrl)] = src.toJson();
      }
    } catch (_) {}

    // 8. SharedPreferences backed stores: Legado books, Search history, Preferences
    try {
      final sp = await SharedPreferences.getInstance();
      final rawLegadoBooks = sp.getString(_legadoSavedBooksKey);
      if (rawLegadoBooks != null && rawLegadoBooks.isNotEmpty) {
        final decoded = jsonDecode(rawLegadoBooks);
        if (decoded is Map) {
          for (final e in decoded.entries) {
            if (e.value is Map) {
              out['legado_books']![e.key.toString()] =
                  Map<String, dynamic>.from(e.value as Map);
            }
          }
        }
      }

      final searchItems = sp.getStringList(_searchHistoryKey);
      if (searchItems != null && searchItems.isNotEmpty) {
        out['search_history']!['list'] = {'items': searchItems};
      }

      if (includePreferences) {
        final themes = PortableSettingsStore.captureTheme(sp);
        if (!themes.isEmpty) {
          out['preferences']!['themes'] = themes.toJson();
        }
        final settings = PortableSettingsStore.captureSettings(sp);
        if (!settings.isEmpty) {
          out['preferences']!['settings'] = settings.toJson();
        }
      }
    } catch (_) {}

    // 9. Digg store
    try {
      if (Hive.isBoxOpen(DiggStore.boxName)) {
        final box = Hive.box<dynamic>(DiggStore.boxName);
        for (final key in box.keys) {
          out['digg']![key.toString()] = {'v': box.get(key) ?? true};
        }
      }
    } catch (_) {}

    return out;
  }

  /// Applies pulled remote records into local stores.
  ///
  /// For `history` records written by *another* device where the local device
  /// already has a significantly different reading/playback position, we DO NOT
  /// silently overwrite local progress — instead we register a
  /// [RemoteProgressConflict] on [RemoteProgressAdvisor] so the reader/player
  /// prompts the user ("跳转到云端进度" vs "保留本机进度").
  static Future<void> applyRemoteRecords(
    List<CloudSyncRemoteRecord> records, {
    required String localDeviceId,
    required bool applyPreferences,
  }) async {
    if (records.isEmpty) return;

    final shaIndex = await _localBookShaIndex();
    final localHistoryByEntity = <String, Map<String, dynamic>>{};
    if (LibraryStore.instance.isInitialized) {
      for (final entry in LibraryStore.instance.historySnapshot()) {
        final norm = _normalizeHistory(entry, shaIndex.localToSha);
        if (norm != null) {
          localHistoryByEntity[norm.entityKey] = entry;
        }
      }
    }

    final pendingReadTimeDays = <String, Map<String, double>>{};
    final pendingReadTimeKinds = <String, String>{};
    final pendingGroupMap = <String, dynamic>{};
    final pendingAssignmentMap = <String, dynamic>{};
    final pendingBookmarks = <ReaderBookmark>[];
    final pendingUnderlines = <ReaderUnderline>[];
    final pendingRangeUnderlines = <ReaderRangeUnderline>[];
    final pendingLegadoSources = <LegadoBookSource>[];
    final pendingLegadoBooks = <String, dynamic>{};
    final pendingTextRules = <TextReplacementRule>[];
    bool? pendingTextRulesEnabled;
    List<String>? remoteSearchHistory;
    Map<String, dynamic>? remoteThemesJson;
    Map<String, dynamic>? remoteSettingsJson;

    for (final rec in records) {
      // Skip echoes of our own writes unless they carry merged server data.
      final fromSelf = rec.deviceId == localDeviceId;

      switch (rec.namespace) {
        case 'history':
          await _applyHistoryRecord(
            rec,
            fromSelf: fromSelf,
            localHistoryByEntity: localHistoryByEntity,
            shaToLocal: shaIndex.shaToLocal,
          );
          break;

        case 'watched':
          if (!LibraryStore.instance.isInitialized) break;
          if (rec.deleted) {
            await LibraryStore.instance.forgetWatchedEpisodes(rec.entityKey);
          } else if (rec.payload != null) {
            final eps = rec.payload!['episodes'];
            if (eps is Map && eps.isNotEmpty) {
              await LibraryStore.instance.markEpisodeWatched(
                rec.entityKey,
                eps.keys.map((e) => e.toString()),
              );
            }
          }
          break;

        case 'shelf':
          if (!ShelfStore.instance.isReady) break;
          await _applyShelfRecord(rec);
          break;

        case 'shelf_groups':
          if (!rec.deleted && rec.payload != null) {
            if (rec.entityKey.startsWith('gp|')) {
              pendingGroupMap[rec.entityKey.substring(3)] = rec.payload!;
            } else if (rec.entityKey.startsWith('ga|')) {
              pendingAssignmentMap[rec.entityKey.substring(3)] = rec.payload!;
            }
          }
          break;

        case 'reader_marks':
          if (!rec.deleted && rec.payload != null) {
            final map = Map<String, dynamic>.from(rec.payload!);
            final rawBookId = map['bookId']?.toString() ?? '';
            if (rawBookId.startsWith('$_localSha256Source:')) {
              final sha = rawBookId.substring('$_localSha256Source:'.length);
              final localId = shaIndex.shaToLocal[sha];
              if (localId == null) break;
              map['bookId'] = localId;
            }
            if (rec.entityKey.startsWith('bm|')) {
              final bm = ReaderBookmark.fromMap(map);
              if (bm != null) pendingBookmarks.add(bm);
            } else if (rec.entityKey.startsWith('up|')) {
              final u = ReaderUnderline.fromMap(map);
              if (u != null) pendingUnderlines.add(u);
            } else if (rec.entityKey.startsWith('ur|')) {
              final r = ReaderRangeUnderline.fromMap(map);
              if (r != null) pendingRangeUnderlines.add(r);
            }
          }
          break;

        case 'read_time':
          if (!rec.deleted && rec.payload != null) {
            var mediaKey = rec.payload!['mediaKey']?.toString() ?? '';
            final day = rec.payload!['day']?.toString() ?? '';
            final seconds = (rec.payload!['seconds'] as num?)?.toDouble() ?? 0;
            final kind = rec.payload!['kind']?.toString() ?? '';
            if (mediaKey.startsWith('$_localSha256Source:')) {
              final sha = mediaKey.substring('$_localSha256Source:'.length);
              mediaKey = shaIndex.shaToLocal[sha] ?? '';
            }
            if (mediaKey.isNotEmpty && day.isNotEmpty && seconds > 0) {
              (pendingReadTimeDays[mediaKey] ??= {})[day] = seconds;
              if (kind.isNotEmpty) pendingReadTimeKinds[mediaKey] = kind;
            }
          }
          break;

        case 'legado_sources':
          if (!rec.deleted && rec.payload != null) {
            try {
              final parsed = LegadoBookSource.parseJsonText(
                jsonEncode([rec.payload!]),
              );
              pendingLegadoSources.addAll(parsed);
            } catch (_) {}
          }
          break;

        case 'legado_books':
          if (!rec.deleted && rec.payload != null) {
            pendingLegadoBooks[rec.entityKey] = rec.payload!;
          }
          break;

        case 'search_history':
          if (!rec.deleted && rec.payload?['items'] is List) {
            remoteSearchHistory = (rec.payload!['items'] as List)
                .map((e) => e.toString())
                .toList();
          }
          break;

        case 'digg':
          if (Hive.isBoxOpen(DiggStore.boxName)) {
            final box = Hive.box<dynamic>(DiggStore.boxName);
            if (rec.deleted) {
              await box.delete(rec.entityKey);
            } else {
              await box.put(rec.entityKey, rec.payload?['v'] ?? true);
            }
          }
          break;

        case 'text_replacements':
          if (!rec.deleted && rec.payload != null) {
            if (rec.entityKey == 'meta') {
              pendingTextRulesEnabled = rec.payload!['enabled'] as bool?;
            } else if (rec.entityKey.startsWith('rule|')) {
              try {
                pendingTextRules.add(
                  TextReplacementRule.fromJson(rec.payload!),
                );
              } catch (_) {}
            }
          }
          break;

        case 'preferences':
          if (applyPreferences && !rec.deleted && rec.payload != null) {
            if (rec.entityKey == 'themes') {
              remoteThemesJson = rec.payload!;
            } else if (rec.entityKey == 'settings') {
              remoteSettingsJson = rec.payload!;
            }
          }
          break;
      }
    }

    // Batch-apply domain aggregates
    if (pendingReadTimeDays.isNotEmpty && LibraryStore.instance.isInitialized) {
      await LibraryStore.instance.mergeReadTimeBackup(
        days: pendingReadTimeDays,
        kinds: pendingReadTimeKinds,
      );
    }
    if ((pendingGroupMap.isNotEmpty || pendingAssignmentMap.isNotEmpty) &&
        ShelfGroupStore.instance.isReady) {
      try {
        await ShelfGroupStore.instance.mergeBackup({
          'version': 1,
          'groups': pendingGroupMap,
          'assignments': pendingAssignmentMap,
        });
      } catch (_) {}
    }
    if (pendingBookmarks.isNotEmpty && ReaderBookmarkStore.hiveReady) {
      try {
        await ReaderBookmarkStore.instance.mergeBackup(pendingBookmarks);
      } catch (_) {}
    }
    if ((pendingUnderlines.isNotEmpty || pendingRangeUnderlines.isNotEmpty) &&
        ReaderUnderlineStore.hiveReady) {
      try {
        await ReaderUnderlineStore.instance.mergeBackup(
          pendingUnderlines,
          pendingRangeUnderlines,
        );
      } catch (_) {}
    }
    if (pendingLegadoSources.isNotEmpty) {
      try {
        await LegadoSourceStore.instance.upsertAll(pendingLegadoSources);
      } catch (_) {}
    }
    if (pendingTextRules.isNotEmpty) {
      try {
        await TextReplacementStore.instance.mergeBackup(
          TextReplacementsBackup(
            enabled: pendingTextRulesEnabled ?? true,
            rules: pendingTextRules,
          ),
        );
      } catch (_) {}
    }

    // SharedPreferences merges
    if (pendingLegadoBooks.isNotEmpty ||
        remoteSearchHistory != null ||
        remoteThemesJson != null ||
        remoteSettingsJson != null) {
      try {
        final sp = await SharedPreferences.getInstance();
        if (pendingLegadoBooks.isNotEmpty) {
          final raw = sp.getString(_legadoSavedBooksKey);
          final existing = <String, dynamic>{};
          if (raw != null && raw.isNotEmpty) {
            final decoded = jsonDecode(raw);
            if (decoded is Map) {
              existing.addAll(decoded.cast<String, dynamic>());
            }
          }
          existing.addAll(pendingLegadoBooks);
          await sp.setString(_legadoSavedBooksKey, jsonEncode(existing));
        }

        if (remoteSearchHistory != null) {
          final local = sp.getStringList(_searchHistoryKey) ?? const <String>[];
          final merged = normalizeSearchHistory([
            ...local,
            ...remoteSearchHistory,
          ]);
          await sp.setStringList(_searchHistoryKey, merged);
        }

        var reloadedPrefs = false;
        if (remoteThemesJson != null) {
          final themeBackup = ThemeBackup.fromJson(remoteThemesJson);
          if (!themeBackup.isEmpty) {
            await PortableSettingsStore.applyTheme(sp, themeBackup);
            reloadedPrefs = true;
          }
        }
        if (remoteSettingsJson != null) {
          final settingsBackup = PortableSettingsBackup.fromJson(
            remoteSettingsJson,
            allowlist: portableSettingsAllowlist,
          );
          if (!settingsBackup.isEmpty) {
            await PortableSettingsStore.applySettings(sp, settingsBackup);
            reloadedPrefs = true;
          }
        }
        if (reloadedPrefs) {
          await PortableSettingsStore.reloadAllInMemoryStores(sp);
        }
      } catch (_) {}
    }
  }

  static Future<void> _applyHistoryRecord(
    CloudSyncRemoteRecord rec, {
    required bool fromSelf,
    required Map<String, Map<String, dynamic>> localHistoryByEntity,
    required Map<String, String> shaToLocal,
  }) async {
    if (!LibraryStore.instance.isInitialized) return;

    final parsed = _parseEntityKey(rec.entityKey);
    if (parsed == null) return;
    var source = parsed.source;
    final kind = parsed.kind;
    var contentId = parsed.id;

    if (source == _localSha256Source) {
      final localId = shaToLocal[contentId];
      if (localId == null) return; // Local file not imported on this device.
      contentId = localId;
      source = ShelfIdentity.fanqie;
    }

    if (rec.deleted) {
      await LibraryStore.instance.removeHistoryEntry(
        contentId,
        kind,
        source: source,
      );
      RemoteProgressAdvisor.instance.dismiss(rec.entityKey);
      return;
    }

    final payload = rec.payload;
    if (payload == null) return;

    final storageKey = historyStorageKeyFor(contentId, kind, source: source);
    final hydrated = Map<String, dynamic>.from(payload)
      ..['id'] = storageKey
      ..['kind'] = kind
      ..['source'] = source;
    if (storageKey != contentId) {
      hydrated['contentId'] = contentId;
    }

    final existingLocal = localHistoryByEntity[rec.entityKey];
    if (existingLocal == null) {
      await LibraryStore.instance.addHistory(hydrated);
      return;
    }

    if (!fromSelf &&
        RemoteProgressAdvisor.isSignificantProgressDiff(
          existingLocal,
          hydrated,
        )) {
      // Do NOT silently clobber local progress! Queue a cross-device prompt.
      RemoteProgressAdvisor.instance.recordConflict(
        RemoteProgressConflict(
          entityKey: rec.entityKey,
          kind: kind,
          contentId: contentId,
          source: source,
          title: (hydrated['title'] ?? existingLocal['title'] ?? '').toString(),
          remoteDeviceId: rec.deviceId,
          remoteDeviceName: rec.deviceName,
          remoteServerTime: rec.serverTime,
          localEntry: Map<String, dynamic>.from(existingLocal),
          remoteEntry: hydrated,
        ),
      );
      return;
    }

    // Small diff or same-device record: only update if remote is newer.
    final localTime = (existingLocal['time'] as num?)?.toInt() ?? 0;
    final remoteTime = (hydrated['time'] as num?)?.toInt() ?? rec.clientTime;
    if (remoteTime > localTime) {
      await LibraryStore.instance.addHistory(hydrated);
    }
  }

  static Future<void> _applyShelfRecord(CloudSyncRemoteRecord rec) async {
    final parsed = _parseEntityKey(rec.entityKey);
    if (parsed == null) return;

    if (rec.deleted) {
      final storageKey = ShelfStore.keyFor(
        parsed.kind,
        parsed.id,
        source: parsed.source,
      );
      await ShelfStore.instance.removeKeys([storageKey]);
      return;
    }

    final payload = rec.payload;
    if (payload == null) return;
    final record = _shelfFromJson(payload);
    if (record == null) return;
    await ShelfStore.instance.updateRecord(record);
  }

  /// Parses `<source>/<kind>:<id>`.
  static ({String source, String kind, String id})? _parseEntityKey(
    String key,
  ) {
    final slash = key.indexOf('/');
    if (slash <= 0) return null;
    final source = key.substring(0, slash);
    final rest = key.substring(slash + 1);
    final colon = rest.indexOf(':');
    if (colon <= 0) return null;
    final kind = rest.substring(0, colon);
    final id = rest.substring(colon + 1);
    if (id.isEmpty) return null;
    return (source: source, kind: kind, id: id);
  }
}
