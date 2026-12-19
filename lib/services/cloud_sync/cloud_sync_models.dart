import 'dart:convert';

/// Configuration for the personal Cloudflare Workers + D1 incremental sync backend.
class CloudSyncConfig {
  const CloudSyncConfig({
    this.enabled = false,
    this.endpoint = '',
    this.token = '',
    this.deviceId = '',
    this.deviceName = '',
    this.syncPreferences = false,
  });

  final bool enabled;
  final String endpoint;
  final String token;
  final String deviceId;
  final String deviceName;
  final bool syncPreferences;

  bool get isConfigured =>
      endpoint.trim().isNotEmpty && token.trim().isNotEmpty;

  String get normalizedEndpoint {
    var url = endpoint.trim();
    while (url.endsWith('/')) {
      url = url.substring(0, url.length - 1);
    }
    return url;
  }

  CloudSyncConfig copyWith({
    bool? enabled,
    String? endpoint,
    String? token,
    String? deviceId,
    String? deviceName,
    bool? syncPreferences,
  }) => CloudSyncConfig(
    enabled: enabled ?? this.enabled,
    endpoint: endpoint ?? this.endpoint,
    token: token ?? this.token,
    deviceId: deviceId ?? this.deviceId,
    deviceName: deviceName ?? this.deviceName,
    syncPreferences: syncPreferences ?? this.syncPreferences,
  );

  Map<String, dynamic> toPublicJson() => {
    'enabled': enabled,
    'endpoint': endpoint,
    'deviceId': deviceId,
    'deviceName': deviceName,
    'syncPreferences': syncPreferences,
  };

  factory CloudSyncConfig.fromJson(
    Map<dynamic, dynamic> raw, {
    String token = '',
  }) => CloudSyncConfig(
    enabled: raw['enabled'] == true,
    endpoint: raw['endpoint']?.toString() ?? '',
    token: token,
    deviceId: raw['deviceId']?.toString() ?? '',
    deviceName: raw['deviceName']?.toString() ?? '',
    syncPreferences: raw['syncPreferences'] == true,
  );
}

/// One outgoing incremental mutation pushed from this device to the Worker.
class CloudSyncChange {
  const CloudSyncChange({
    required this.namespace,
    required this.entityKey,
    this.payload,
    this.deleted = false,
    required this.clientTime,
    this.browseOnly = false,
  });

  final String namespace;
  final String entityKey;
  final Map<String, dynamic>? payload;
  final bool deleted;
  final int clientTime;
  final bool browseOnly;

  Map<String, dynamic> toJson() => {
    'namespace': namespace,
    'entityKey': entityKey,
    if (!deleted && payload != null) 'payload': payload,
    'deleted': deleted,
    'clientTime': clientTime,
    if (browseOnly) 'browseOnly': true,
  };

  factory CloudSyncChange.fromJson(Map<String, dynamic> raw) => CloudSyncChange(
    namespace: raw['namespace']?.toString() ?? '',
    entityKey: raw['entityKey']?.toString() ?? '',
    payload: raw['payload'] is Map
        ? Map<String, dynamic>.from(raw['payload'] as Map)
        : null,
    deleted: raw['deleted'] == true,
    clientTime: (raw['clientTime'] as num?)?.toInt() ?? 0,
    browseOnly: raw['browseOnly'] == true,
  );
}

/// One incremental record pulled from the Worker.
class CloudSyncRemoteRecord {
  const CloudSyncRemoteRecord({
    required this.namespace,
    required this.entityKey,
    required this.payload,
    required this.deleted,
    required this.revision,
    required this.clientTime,
    required this.serverTime,
    required this.deviceId,
    required this.deviceName,
  });

  final String namespace;
  final String entityKey;
  final Map<String, dynamic>? payload;
  final bool deleted;
  final int revision;
  final int clientTime;
  final int serverTime;
  final String deviceId;
  final String deviceName;

  factory CloudSyncRemoteRecord.fromJson(Map<String, dynamic> raw) =>
      CloudSyncRemoteRecord(
        namespace: raw['namespace']?.toString() ?? '',
        entityKey: raw['entityKey']?.toString() ?? '',
        payload: raw['payload'] is Map
            ? Map<String, dynamic>.from(raw['payload'] as Map)
            : null,
        deleted: raw['deleted'] == true,
        revision: (raw['revision'] as num?)?.toInt() ?? 0,
        clientTime: (raw['clientTime'] as num?)?.toInt() ?? 0,
        serverTime: (raw['serverTime'] as num?)?.toInt() ?? 0,
        deviceId: raw['deviceId']?.toString() ?? '',
        deviceName: raw['deviceName']?.toString() ?? '其他设备',
      );
}

class CloudSyncDeviceInfo {
  const CloudSyncDeviceInfo({
    required this.deviceId,
    required this.deviceName,
    required this.platform,
    required this.lastSyncAt,
    required this.lastRevision,
  });

  final String deviceId;
  final String deviceName;
  final String platform;
  final int lastSyncAt;
  final int lastRevision;

  factory CloudSyncDeviceInfo.fromJson(Map<String, dynamic> raw) =>
      CloudSyncDeviceInfo(
        deviceId: raw['deviceId']?.toString() ?? '',
        deviceName: raw['deviceName']?.toString() ?? '未知设备',
        platform: raw['platform']?.toString() ?? 'unknown',
        lastSyncAt: (raw['lastSyncAt'] as num?)?.toInt() ?? 0,
        lastRevision: (raw['lastRevision'] as num?)?.toInt() ?? 0,
      );
}

class CloudSyncStatusSnapshot {
  const CloudSyncStatusSnapshot({
    required this.latestRevision,
    required this.serverTime,
    required this.counts,
    required this.devices,
  });

  final int latestRevision;
  final int serverTime;
  final Map<String, int> counts;
  final List<CloudSyncDeviceInfo> devices;

  factory CloudSyncStatusSnapshot.fromJson(Map<String, dynamic> raw) {
    final countsMap = <String, int>{};
    if (raw['counts'] is Map) {
      for (final entry in (raw['counts'] as Map).entries) {
        countsMap[entry.key.toString()] = (entry.value as num?)?.toInt() ?? 0;
      }
    }
    final devicesList = <CloudSyncDeviceInfo>[];
    if (raw['devices'] is List) {
      for (final item in raw['devices'] as List) {
        if (item is Map) {
          devicesList.add(
            CloudSyncDeviceInfo.fromJson(Map<String, dynamic>.from(item)),
          );
        }
      }
    }
    return CloudSyncStatusSnapshot(
      latestRevision: (raw['latestRevision'] as num?)?.toInt() ?? 0,
      serverTime: (raw['serverTime'] as num?)?.toInt() ?? 0,
      counts: countsMap,
      devices: devicesList,
    );
  }
}

class CloudSyncPullResponse {
  const CloudSyncPullResponse({
    required this.latestRevision,
    required this.nextSince,
    required this.hasMore,
    required this.records,
  });

  final int latestRevision;
  final int nextSince;
  final bool hasMore;
  final List<CloudSyncRemoteRecord> records;

  factory CloudSyncPullResponse.fromJson(Map<String, dynamic> raw) {
    final list = <CloudSyncRemoteRecord>[];
    if (raw['records'] is List) {
      for (final item in raw['records'] as List) {
        if (item is Map) {
          list.add(
            CloudSyncRemoteRecord.fromJson(Map<String, dynamic>.from(item)),
          );
        }
      }
    }
    return CloudSyncPullResponse(
      latestRevision: (raw['latestRevision'] as num?)?.toInt() ?? 0,
      nextSince: (raw['nextSince'] as num?)?.toInt() ?? 0,
      hasMore: raw['hasMore'] == true,
      records: list,
    );
  }
}

class CloudSyncPushResponse {
  const CloudSyncPushResponse({
    required this.latestRevision,
    required this.accepted,
    required this.skipped,
  });

  final int latestRevision;
  final int accepted;
  final int skipped;

  factory CloudSyncPushResponse.fromJson(Map<String, dynamic> raw) =>
      CloudSyncPushResponse(
        latestRevision: (raw['latestRevision'] as num?)?.toInt() ?? 0,
        accepted: (raw['accepted'] as num?)?.toInt() ?? 0,
        skipped: (raw['skipped'] as num?)?.toInt() ?? 0,
      );
}

/// Pending cross-device progress conflict waiting for the user's explicit
/// decision ("跳转到云端进度" vs "保留本机进度").
class RemoteProgressConflict {
  const RemoteProgressConflict({
    required this.entityKey,
    required this.kind,
    required this.contentId,
    required this.source,
    required this.title,
    required this.remoteDeviceId,
    required this.remoteDeviceName,
    required this.remoteServerTime,
    required this.localEntry,
    required this.remoteEntry,
  });

  final String entityKey;
  final String kind;
  final String contentId;
  final String source;
  final String title;
  final String remoteDeviceId;
  final String remoteDeviceName;
  final int remoteServerTime;
  final Map<String, dynamic> localEntry;
  final Map<String, dynamic> remoteEntry;

  Map<String, dynamic> toJson() => {
    'entityKey': entityKey,
    'kind': kind,
    'contentId': contentId,
    'source': source,
    'title': title,
    'remoteDeviceId': remoteDeviceId,
    'remoteDeviceName': remoteDeviceName,
    'remoteServerTime': remoteServerTime,
    'localEntry': localEntry,
    'remoteEntry': remoteEntry,
  };

  factory RemoteProgressConflict.fromJson(Map<String, dynamic> raw) =>
      RemoteProgressConflict(
        entityKey: raw['entityKey']?.toString() ?? '',
        kind: raw['kind']?.toString() ?? 'book',
        contentId: raw['contentId']?.toString() ?? '',
        source: raw['source']?.toString() ?? 'fanqie',
        title: raw['title']?.toString() ?? '',
        remoteDeviceId: raw['remoteDeviceId']?.toString() ?? '',
        remoteDeviceName: raw['remoteDeviceName']?.toString() ?? '其他设备',
        remoteServerTime: (raw['remoteServerTime'] as num?)?.toInt() ?? 0,
        localEntry: raw['localEntry'] is Map
            ? Map<String, dynamic>.from(raw['localEntry'] as Map)
            : const {},
        remoteEntry: raw['remoteEntry'] is Map
            ? Map<String, dynamic>.from(raw['remoteEntry'] as Map)
            : const {},
      );
}

/// Deterministic JSON serialization for change detection.
String canonicalCloudJson(Object? value) => jsonEncode(_sortCanonical(value));

Object? _sortCanonical(Object? value) {
  if (value is Map) {
    final keys = value.keys.map((e) => e.toString()).toList()..sort();
    return {for (final k in keys) k: _sortCanonical(value[k])};
  }
  if (value is List) {
    return value.map(_sortCanonical).toList();
  }
  return value;
}
