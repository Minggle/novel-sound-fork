import 'dart:async';

import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../services/cloud_sync/cloud_sync_engine.dart';
import '../widgets/settings/settings_widgets.dart';
import 'backup_snapshots_page.dart';

/// Configuration & live status page for the personal Cloudflare Workers + D1
/// incremental cloud sync service.
///
/// Works cleanly on iPhone, Android phones, desktop, and Android TV (D-Pad).
class CloudSyncPage extends StatefulWidget {
  const CloudSyncPage({super.key});

  @override
  State<CloudSyncPage> createState() => _CloudSyncPageState();
}

class _CloudSyncPageState extends State<CloudSyncPage> {
  final _engine = CloudSyncEngine.instance;
  late final TextEditingController _endpointCtrl;
  late final TextEditingController _tokenCtrl;
  late final TextEditingController _deviceNameCtrl;

  bool _enabled = false;
  bool _syncPreferences = false;
  bool _obscureToken = true;
  bool _testing = false;
  bool _saving = false;
  String? _testMessage;
  bool _testOk = false;

  @override
  void initState() {
    super.initState();
    _endpointCtrl = TextEditingController();
    _tokenCtrl = TextEditingController();
    _deviceNameCtrl = TextEditingController();
    _loadInitial();
  }

  Future<void> _loadInitial() async {
    if (!_engine.ready) {
      await _engine.initialize();
    }
    if (!mounted) return;
    final cfg = _engine.config;
    setState(() {
      _enabled = cfg.enabled;
      _syncPreferences = cfg.syncPreferences;
      _endpointCtrl.text = cfg.endpoint;
      _tokenCtrl.text = cfg.token;
      _deviceNameCtrl.text = cfg.deviceName.isNotEmpty
          ? cfg.deviceName
          : CloudSyncEngine.defaultDeviceName();
    });
  }

  @override
  void dispose() {
    _endpointCtrl.dispose();
    _tokenCtrl.dispose();
    _deviceNameCtrl.dispose();
    super.dispose();
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _testConnection() async {
    final endpoint = _endpointCtrl.text.trim();
    final token = _tokenCtrl.text.trim();
    if (endpoint.isEmpty || token.isEmpty) {
      _snack('请先填写服务器地址和访问密钥');
      return;
    }
    setState(() {
      _testing = true;
      _testMessage = null;
    });
    try {
      final snap = await _engine.testConnection(endpoint: endpoint, token: token);
      if (!mounted) return;
      final histCount = snap.counts['history'] ?? 0;
      final shelfCount = snap.counts['shelf'] ?? 0;
      setState(() {
        _testOk = true;
        _testMessage =
            '连接成功！云端版本 v${snap.latestRevision} · 书架 $shelfCount · 记录 $histCount · 设备 ${snap.devices.length} 台';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _testOk = false;
        _testMessage = e.toString();
      });
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _save({bool? forceEnable}) async {
    final endpoint = _endpointCtrl.text.trim();
    final token = _tokenCtrl.text.trim();
    final enable = forceEnable ?? _enabled;
    if (enable && (endpoint.isEmpty || token.isEmpty)) {
      _snack('请填写完整的服务器地址和访问密钥后再启用');
      return;
    }
    setState(() => _saving = true);
    try {
      await _engine.saveConfig(
        _engine.config.copyWith(
          enabled: enable,
          endpoint: endpoint,
          token: token,
          deviceName: _deviceNameCtrl.text.trim(),
          syncPreferences: _syncPreferences,
        ),
      );
      if (!mounted) return;
      setState(() => _enabled = enable);
      _snack(enable ? '私有云同步已保存并开始增量同步' : '私有云同步已暂停');
    } catch (e) {
      _snack('保存失败：$e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SettingsScaffold(
      title: '私有云增量同步 (Cloudflare)',
      body: ListenableBuilder(
        listenable: _engine,
        builder: (context, _) {
          final statusSnap = _engine.lastServerStatus;
          return ListView(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            children: [
              SettingsGroupCard(
                children: [
                  SettingsRow(
                    title: '启用私有云自动同步',
                    icon: LucideIcons.cloud,
                    iconTile: true,
                    subtitle:
                        '全源增量同步（番茄/书旗/Legado/插件/同指纹本地书）：进度、播放记录、已看剧集、书架、书签划线与阅读统计',
                    trailing: SettingsSwitch(
                      value: _enabled,
                      semanticLabel: '启用私有云自动同步',
                      onChanged: _saving
                          ? null
                          : (val) {
                              setState(() => _enabled = val);
                              if (!val ||
                                  (_endpointCtrl.text.trim().isNotEmpty &&
                                      _tokenCtrl.text.trim().isNotEmpty)) {
                                unawaited(_save(forceEnable: val));
                              }
                            },
                    ),
                  ),
                  SettingsRow(
                    title: '同步主题与阅读偏好',
                    icon: LucideIcons.palette,
                    iconTile: true,
                    subtitle: '默认关闭，避免手机、电视、电脑屏幕尺寸不同导致字号互相覆盖',
                    trailing: SettingsSwitch(
                      value: _syncPreferences,
                      semanticLabel: '同步主题与阅读偏好',
                      onChanged: (val) => setState(() => _syncPreferences = val),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              SettingsGroupCard(
                children: [
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        TextField(
                          controller: _endpointCtrl,
                          keyboardType: TextInputType.url,
                          decoration: const InputDecoration(
                            labelText: 'Cloudflare 自定义域名地址',
                            hintText: 'https://sync.yourdomain.com',
                            prefixIcon: Icon(LucideIcons.globe, size: 18),
                            border: OutlineInputBorder(),
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: _tokenCtrl,
                          obscureText: _obscureToken,
                          decoration: InputDecoration(
                            labelText: '访问密钥 (SYNC_TOKEN)',
                            hintText: '填入 wrangler secret put 设置的密钥',
                            prefixIcon: const Icon(LucideIcons.key_round, size: 18),
                            suffixIcon: IconButton(
                              icon: Icon(
                                _obscureToken
                                    ? LucideIcons.eye
                                    : LucideIcons.eye_off,
                                size: 18,
                              ),
                              onPressed: () =>
                                  setState(() => _obscureToken = !_obscureToken),
                            ),
                            border: const OutlineInputBorder(),
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: _deviceNameCtrl,
                          decoration: const InputDecoration(
                            labelText: '本机设备名称',
                            hintText: '如 iPhone / 客厅电视 / 主力安卓',
                            prefixIcon: Icon(LucideIcons.smartphone, size: 18),
                            border: OutlineInputBorder(),
                          ),
                        ),
                        if (_testMessage != null) ...[
                          const SizedBox(height: 12),
                          Text(
                            _testMessage!,
                            style: TextStyle(
                              fontSize: 13,
                              color: _testOk
                                  ? Colors.green.shade700
                                  : Theme.of(context).colorScheme.error,
                            ),
                          ),
                        ],
                        const SizedBox(height: 14),
                        Wrap(
                          spacing: 10,
                          runSpacing: 10,
                          children: [
                            OutlinedButton.icon(
                              onPressed: _testing ? null : _testConnection,
                              icon: _testing
                                  ? const SizedBox(
                                      width: 14,
                                      height: 14,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(LucideIcons.wifi, size: 16),
                              label: const Text('测试连接'),
                            ),
                            FilledButton.icon(
                              onPressed: _saving
                                  ? null
                                  : () => _save(forceEnable: true),
                              icon: const Icon(LucideIcons.check, size: 16),
                              label: const Text('保存并启用'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              SettingsGroupCard(
                children: [
                  SettingsRow(
                    title: _engine.busy ? '正在增量同步…' : '立即增量同步',
                    icon: LucideIcons.refresh_cw,
                    iconTile: true,
                    subtitle: _engine.status,
                    onTap: (_engine.busy || !_engine.enabled)
                        ? null
                        : () => unawaited(_engine.syncNow()),
                  ),
                  SettingsRow(
                    title: '同步前快照与回滚',
                    icon: LucideIcons.clock,
                    iconTile: true,
                    subtitle: '首次云端合并前自动保存本机快照，随时可一键回滚',
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const BackupSnapshotsPage(),
                      ),
                    ),
                  ),
                ],
              ),
              if (statusSnap != null && statusSnap.devices.isNotEmpty) ...[
                const SizedBox(height: 16),
                SettingsGroupCard(
                  children: [
                    for (final dev in statusSnap.devices)
                      SettingsRow(
                        title: dev.deviceName,
                        icon: LucideIcons.monitor_smartphone,
                        iconTile: true,
                        subtitle:
                            '平台：${dev.platform} · 版本 v${dev.lastRevision}',
                      ),
                  ],
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}
