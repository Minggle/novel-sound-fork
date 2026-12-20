import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../models/media_item.dart';
import '../pages/api_service_page.dart';
// [FORK: cloud-sync]
import '../pages/cloud_sync_page.dart';
import '../services/cloud_sync/cloud_sync_engine.dart';
import '../pages/home_provider.dart';
import '../pages/proxy_settings_page.dart';
import '../services/app_build_info.dart';
import '../services/library_store.dart';
import '../services/media_history_store.dart';
import '../services/shelf_store.dart';
import '../services/tv_mode.dart';
import 'tv_focus_widgets.dart';
import 'tv_search_view.dart';
import 'tv_series_detail_page.dart';

final _tvDramaFeedProvider = NotifierProvider<HomeNotifier, HomeState>(
  () => HomeNotifier(
    initialTabIndex: dramaTabIndex,
    usesLocalTabs: true,
    keepManjuInVideoFeed: false,
  ),
);

final _tvManjuFeedProvider = NotifierProvider<HomeNotifier, HomeState>(
  () => HomeNotifier(
    initialTabIndex: HomeNotifier.tabs.indexOf('漫剧'),
    usesLocalTabs: true,
  ),
);

/// 专为电视端打造的极简首页壳（仅保留短剧 / 漫剧核心体验）。
class TvShellPage extends ConsumerStatefulWidget {
  const TvShellPage({super.key, this.onExitApp});

  final VoidCallback? onExitApp;

  @override
  ConsumerState<TvShellPage> createState() => _TvShellPageState();
}

class _TvShellPageState extends ConsumerState<TvShellPage> {
  static const _exitBackWindow = Duration(seconds: 2);

  int _selectedNav = 0;
  DateTime? _lastBackAt;

  final List<FocusNode> _navFocusNodes = List.generate(
    5,
    (i) => FocusNode(debugLabel: 'tv-nav-$i'),
  );
  final FocusScopeNode _contentScope = FocusScopeNode(
    debugLabel: 'tv-content-scope',
  );

  static const _navItems = <(IconData, String)>[
    (LucideIcons.clapperboard, '短剧'),
    (LucideIcons.sparkles, '漫剧'),
    (LucideIcons.search, '搜索'),
    (LucideIcons.clock, '记录'),
    (LucideIcons.settings, '设置'),
  ];

  @override
  void initState() {
    super.initState();
    Future.microtask(() {
      if (!mounted) return;
      final drama = ref.read(_tvDramaFeedProvider);
      if (drama.items.isEmpty && !drama.pagination.isLoading) {
        unawaited(ref.read(_tvDramaFeedProvider.notifier).load());
      }
      final manju = ref.read(_tvManjuFeedProvider);
      if (manju.items.isEmpty && !manju.pagination.isLoading) {
        unawaited(ref.read(_tvManjuFeedProvider.notifier).load());
      }
    });
  }

  @override
  void dispose() {
    for (final node in _navFocusNodes) {
      node.dispose();
    }
    _contentScope.dispose();
    super.dispose();
  }

  void _focusLeftRail() {
    _lastBackAt = null;
    _navFocusNodes[_selectedNav].requestFocus();
  }

  /// Moves D-Pad focus from the left rail into the currently visible right-hand
  /// content pane without relying on a shared FocusNode across tabs.
  void _focusRightContent() {
    final candidates = _contentScope.traversalDescendants
        .where((node) => node.canRequestFocus && node.context != null)
        .toList(growable: false);
    if (candidates.isEmpty) {
      _contentScope.requestFocus();
      return;
    }
    // Prefer an explicit content entry (e.g. search box, settings first button)
    // or the first visible poster card over top-right toolbar buttons.
    final preferred = candidates.cast<FocusNode?>().firstWhere(
      (n) =>
          n?.debugLabel == 'tv-entry' ||
          n?.debugLabel == 'tv-poster-card' ||
          n?.debugLabel == 'tv-search-input',
      orElse: () => null,
    );
    (preferred ?? candidates.first).requestFocus();
  }

  bool get _isFocusInRail => _navFocusNodes.any((n) => n.hasFocus);

  void _selectNav(int index) {
    if (_selectedNav == index) return;
    _lastBackAt = null;
    setState(() => _selectedNav = index);
  }

  void _openItem(MediaItem item) {
    final seriesId = (item.seriesId != null && item.seriesId!.isNotEmpty)
        ? item.seriesId!
        : item.id;
    if (seriesId.isEmpty) return;
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => TvSeriesDetailPage(
            seriesId: seriesId,
            kind: item.kind == 'manju' ? 'manju' : 'video',
            title: item.title,
            cover: item.cover,
            intro: item.intro,
          ),
        ),
      ),
    );
  }

  void _handleBackPressed() {
    // 1. 焦点在右侧内容区时，按返回键优先把焦点拉回左侧导航栏
    if (!_isFocusInRail) {
      _lastBackAt = null;
      _navFocusNodes[_selectedNav].requestFocus();
      return;
    }
    // 2. 不在「短剧」首页时，先切回「短剧」
    if (_selectedNav != 0) {
      _lastBackAt = null;
      setState(() => _selectedNav = 0);
      _navFocusNodes[0].requestFocus();
      return;
    }
    // 3. 在导航栏首页，双击返回退出应用
    final now = DateTime.now();
    if (_lastBackAt != null && now.difference(_lastBackAt!) <= _exitBackWindow) {
      _lastBackAt = null;
      ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
      (widget.onExitApp ?? SystemNavigator.pop)();
      return;
    }
    _lastBackAt = now;
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(
      const SnackBar(
        content: Text(
          '再按一次返回键退出应用',
          style: TextStyle(fontSize: 16),
        ),
        duration: _exitBackWindow,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: ThemeData.dark(useMaterial3: true),
      child: PopScope<Object?>(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _handleBackPressed();
        },
        child: Scaffold(
          backgroundColor: TvPalette.bg,
          body: SafeArea(
            child: Row(
              children: [
                _buildLeftRail(),
                Expanded(
                  child: FocusScope(
                    node: _contentScope,
                    child: _buildBody(),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLeftRail() {
    return Container(
      width: 212,
      decoration: const BoxDecoration(
        color: TvPalette.railBg,
        border: Border(right: BorderSide(color: TvPalette.border, width: 1)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      child: FocusTraversalGroup(
        policy: OrderedTraversalPolicy(),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: TvPalette.accent,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  alignment: Alignment.center,
                  child: const Icon(
                    LucideIcons.tv,
                    color: Colors.white,
                    size: 22,
                  ),
                ),
                const SizedBox(width: 12),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '什锦铺',
                        style: TextStyle(
                          color: TvPalette.textPrimary,
                          fontSize: 20,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      Text(
                        'TV 剧场版',
                        style: TextStyle(
                          color: TvPalette.accent,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 28),
            for (var i = 0; i < _navItems.length; i++) ...[
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: TvFocusable(
                  focusNode: _navFocusNodes[i],
                  autofocus: i == 0,
                  onActivate: () {
                    _selectNav(i);
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (mounted) _focusRightContent();
                    });
                  },
                  onFocusChange: (focused) {
                    if (focused) {
                      _selectNav(i);
                    }
                  },
                  onKeyEvent: (node, event) {
                    if (event is KeyDownEvent &&
                        event.logicalKey == LogicalKeyboardKey.arrowRight) {
                      _focusRightContent();
                      return KeyEventResult.handled;
                    }
                    return KeyEventResult.ignored;
                  },
                  focusScale: 1.03,
                  borderRadius: BorderRadius.circular(14),
                  builder: (context, focused) {
                    final selected = _selectedNav == i;
                    final bg = focused
                        ? TvPalette.accent
                        : (selected
                              ? TvPalette.accentSoft
                              : Colors.transparent);
                    final fg = focused
                        ? Colors.white
                        : (selected
                              ? TvPalette.textPrimary
                              : TvPalette.textSecondary);
                    return Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 14,
                      ),
                      decoration: BoxDecoration(
                        color: bg,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        children: [
                          Icon(_navItems[i].$1, size: 22, color: fg),
                          const SizedBox(width: 14),
                          Text(
                            _navItems[i].$2,
                            style: TextStyle(
                              color: fg,
                              fontSize: 18,
                              fontWeight: selected || focused
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ],
            const Spacer(),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 6),
              child: Text(
                '方向键选片 · OK播放\n左键/返回键回导航栏',
                style: TextStyle(
                  color: TvPalette.textMuted,
                  fontSize: 12.5,
                  height: 1.5,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBody() {
    return switch (_selectedNav) {
      0 => _TvFeedGridView(
        key: const ValueKey('tv-feed-drama'),
        title: '热门短剧',
        isManju: false,
        provider: _tvDramaFeedProvider,
        onOpenItem: _openItem,
        onRequestLeftRail: _focusLeftRail,
      ),
      1 => _TvFeedGridView(
        key: const ValueKey('tv-feed-manju'),
        title: '精选漫剧',
        isManju: true,
        provider: _tvManjuFeedProvider,
        onOpenItem: _openItem,
        onRequestLeftRail: _focusLeftRail,
      ),
      2 => TvSearchView(
        onOpenItem: _openItem,
        onRequestLeftRail: _focusLeftRail,
      ),
      3 => _TvRecordsView(
        onOpenItem: _openItem,
        onRequestLeftRail: _focusLeftRail,
      ),
      _ => _TvSettingsView(
        onExitApp: widget.onExitApp,
        onRequestLeftRail: _focusLeftRail,
      ),
    };
  }
}

class _TvFeedGridView extends ConsumerWidget {
  const _TvFeedGridView({
    super.key,
    required this.title,
    required this.isManju,
    required this.provider,
    required this.onOpenItem,
    required this.onRequestLeftRail,
  });

  final String title;
  final bool isManju;
  final NotifierProvider<HomeNotifier, HomeState> provider;
  final ValueChanged<MediaItem> onOpenItem;
  final VoidCallback onRequestLeftRail;

  KeyEventResult _leftToRail(FocusNode _, KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.arrowLeft) {
      onRequestLeftRail();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(provider);
    final items = state.items;

    return Padding(
      padding: const EdgeInsets.fromLTRB(32, 24, 32, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                title,
                style: const TextStyle(
                  color: TvPalette.textPrimary,
                  fontSize: 28,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(width: 14),
              if (items.isNotEmpty)
                Text(
                  '已加载 ${items.length} 部',
                  style: const TextStyle(
                    color: TvPalette.textSecondary,
                    fontSize: 15,
                  ),
                ),
              const Spacer(),
              TvActionButton(
                compact: true,
                icon: LucideIcons.refresh_cw,
                label: state.pagination.isLoading ? '刷新中…' : '换一批 / 刷新',
                onKeyEvent: _leftToRail,
                onPressed: state.pagination.isLoading
                    ? null
                    : () => unawaited(
                        ref.read(provider.notifier).load(manualRefresh: true),
                      ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          Expanded(child: _buildGrid(context, ref, state)),
        ],
      ),
    );
  }

  Widget _buildGrid(BuildContext context, WidgetRef ref, HomeState state) {
    if (state.pagination.isLoading && state.items.isEmpty) {
      return const Center(
        child: CircularProgressIndicator(color: TvPalette.accent),
      );
    }
    if (state.error != null && state.items.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '加载失败：${state.error}',
              style: const TextStyle(
                color: TvPalette.textSecondary,
                fontSize: 17,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 18),
            TvActionButton(
              primary: true,
              icon: LucideIcons.refresh_cw,
              label: '重新加载',
              onPressed: () => unawaited(
                ref.read(provider.notifier).load(manualRefresh: true),
              ),
            ),
          ],
        ),
      );
    }
    if (state.items.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              '暂时没有获取到片单',
              style: TextStyle(color: TvPalette.textSecondary, fontSize: 18),
            ),
            const SizedBox(height: 16),
            TvActionButton(
              primary: true,
              icon: LucideIcons.refresh_cw,
              label: '重试',
              onPressed: () => unawaited(
                ref.read(provider.notifier).load(manualRefresh: true),
              ),
            ),
          ],
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final cols = (constraints.maxWidth / 215).floor().clamp(3, 5);
        return GridView.builder(
          padding: const EdgeInsets.only(top: 6, bottom: 28, right: 6),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: cols,
            crossAxisSpacing: 20,
            mainAxisSpacing: 22,
            childAspectRatio: 0.64,
          ),
          itemCount: state.items.length,
          itemBuilder: (context, index) {
            final item = state.items[index];
            final itemIsManju = isManju || item.kind == 'manju';
            final subtitle = item.ep.isNotEmpty
                ? item.ep
                : (item.categories.isNotEmpty
                      ? item.categories.take(2).join(' · ')
                      : item.badge);
            return TvPosterCard(
              title: item.title,
              coverUrl: item.cover,
              subtitle: subtitle,
              badge: itemIsManju ? '漫剧' : (item.tag?.text ?? '短剧'),
              isManju: itemIsManju,
              onKeyEvent: index % cols == 0 ? _leftToRail : null,
              onTap: () => onOpenItem(item),
              onFocusChange: (focused) {
                if (focused &&
                    index >= state.items.length - cols * 2 &&
                    !state.pagination.isLoadMore &&
                    state.hasMore) {
                  unawaited(ref.read(provider.notifier).loadMore());
                }
              },
            );
          },
        );
      },
    );
  }
}

/// 电视端「最近观看」与「我的收藏」视图。
class _TvRecordsView extends StatefulWidget {
  const _TvRecordsView({
    required this.onOpenItem,
    required this.onRequestLeftRail,
  });

  final ValueChanged<MediaItem> onOpenItem;
  final VoidCallback onRequestLeftRail;

  @override
  State<_TvRecordsView> createState() => _TvRecordsViewState();
}

class _TvRecordsViewState extends State<_TvRecordsView> {
  bool _showShelf = false;
  List<MediaItem> _historyItems = const [];
  List<MediaItem> _shelfItems = const [];

  @override
  void initState() {
    super.initState();
    _reload();
    ShelfStore.instance.listenable.addListener(_reload);
    if (LibraryStore.instance.isInitialized) {
      LibraryStore.instance.historyListenable.addListener(_reload);
    }
  }

  @override
  void dispose() {
    ShelfStore.instance.listenable.removeListener(_reload);
    if (LibraryStore.instance.isInitialized) {
      LibraryStore.instance.historyListenable.removeListener(_reload);
    }
    super.dispose();
  }

  KeyEventResult _leftToRail(FocusNode _, KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.arrowLeft) {
      widget.onRequestLeftRail();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _reload() {
    final rawHistory = LibraryStore.instance.historySnapshot();
    final historyItems = <MediaItem>[];
    final seenHistory = <String>{};
    for (final entry in rawHistory) {
      final kind = entry['kind']?.toString() ?? '';
      if (!isVideoKind(kind)) continue;
      final id = historyContentId(entry);
      if (id.isEmpty || !seenHistory.add('$kind:$id')) continue;
      final ep = (entry['episode'] as num?)?.toInt();
      historyItems.add(
        MediaItem(
          id: id,
          seriesId: id,
          title: entry['title']?.toString() ?? '未命名剧集',
          cover: entry['cover']?.toString() ?? '',
          author: '',
          badge: kind == 'manju' ? '漫剧' : '短剧',
          ep: ep != null ? '上次看到第 ${ep + 1} 集' : '',
          kind: kind,
        ),
      );
    }

    final shelfItems = <MediaItem>[
      for (final record in ShelfStore.instance.records())
        if (isVideoKind(record.item.kind)) record.item,
    ];

    if (mounted) {
      setState(() {
        _historyItems = historyItems;
        _shelfItems = shelfItems;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final list = _showShelf ? _shelfItems : _historyItems;
    return Padding(
      padding: const EdgeInsets.fromLTRB(32, 24, 32, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Text(
                '观看记录与收藏',
                style: TextStyle(
                  color: TvPalette.textPrimary,
                  fontSize: 28,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(width: 24),
              TvActionButton(
                compact: true,
                selected: !_showShelf,
                icon: LucideIcons.clock,
                label: '最近观看 (${_historyItems.length})',
                onKeyEvent: _leftToRail,
                onPressed: () => setState(() => _showShelf = false),
              ),
              const SizedBox(width: 12),
              TvActionButton(
                compact: true,
                selected: _showShelf,
                icon: LucideIcons.heart,
                label: '我的收藏 (${_shelfItems.length})',
                onPressed: () => setState(() => _showShelf = true),
              ),
              const Spacer(),
              TvActionButton(
                compact: true,
                icon: LucideIcons.refresh_cw,
                label: '刷新',
                onPressed: _reload,
              ),
            ],
          ),
          const SizedBox(height: 20),
          Expanded(
            child: list.isEmpty
                ? Center(
                    child: Text(
                      _showShelf ? '还没有收藏任何短剧或漫剧' : '还没有观看记录，去片库挑一部吧',
                      style: const TextStyle(
                        color: TvPalette.textSecondary,
                        fontSize: 18,
                      ),
                    ),
                  )
                : LayoutBuilder(
                    builder: (context, constraints) {
                      final cols = (constraints.maxWidth / 215)
                          .floor()
                          .clamp(3, 5);
                      return GridView.builder(
                        padding: const EdgeInsets.only(
                          top: 6,
                          bottom: 24,
                          right: 6,
                        ),
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: cols,
                          crossAxisSpacing: 20,
                          mainAxisSpacing: 22,
                          childAspectRatio: 0.64,
                        ),
                        itemCount: list.length,
                        itemBuilder: (context, index) {
                          final item = list[index];
                          final isManju = item.kind == 'manju';
                          return TvPosterCard(
                            title: item.title,
                            coverUrl: item.cover,
                            subtitle: item.ep.isNotEmpty
                                ? item.ep
                                : (isManju ? '漫剧' : '短剧'),
                            badge: isManju ? '漫剧' : '短剧',
                            isManju: isManju,
                            onKeyEvent: index % cols == 0 ? _leftToRail : null,
                            onTap: () => widget.onOpenItem(item),
                          );
                        },
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

/// 电视端精简设置视图。
class _TvSettingsView extends StatefulWidget {
  const _TvSettingsView({
    this.onExitApp,
    required this.onRequestLeftRail,
  });

  final VoidCallback? onExitApp;
  final VoidCallback onRequestLeftRail;

  @override
  State<_TvSettingsView> createState() => _TvSettingsViewState();
}

class _TvSettingsViewState extends State<_TvSettingsView> {
  KeyEventResult _leftToRail(FocusNode _, KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.arrowLeft) {
      widget.onRequestLeftRail();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }
  @override
  Widget build(BuildContext context) {
    final tv = TvModeService.instance;
    return Padding(
      padding: const EdgeInsets.fromLTRB(32, 24, 32, 24),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '电视端设置',
              style: TextStyle(
                color: TvPalette.textPrimary,
                fontSize: 28,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 24),
            _settingCard(
              title: '界面模式',
              subtitle:
                  '当前硬件检测：${tv.deviceIsTv ? "Android TV 设备" : "普通 Android 设备"}',
              child: Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  TvActionButton(
                    compact: true,
                    selected: tv.override == TvModeOverride.auto,
                    label: '自动识别',
                    onKeyEvent: _leftToRail,
                    onPressed: () async {
                      await tv.setOverride(TvModeOverride.auto);
                      if (mounted) setState(() {});
                    },
                  ),
                  TvActionButton(
                    compact: true,
                    selected: tv.override == TvModeOverride.on,
                    label: '始终 TV 极简版',
                    onPressed: () async {
                      await tv.setOverride(TvModeOverride.on);
                      if (mounted) setState(() {});
                    },
                  ),
                  TvActionButton(
                    compact: true,
                    selected: tv.override == TvModeOverride.off,
                    label: '切换回手机完整版',
                    onPressed: () async {
                      await tv.setOverride(TvModeOverride.off);
                      if (mounted) setState(() {});
                    },
                  ),
                ],
              ),
            ),
            const SizedBox(height: 18),
            // [FORK: cloud-sync]
            ListenableBuilder(
              listenable: CloudSyncEngine.instance,
              builder: (context, _) {
                final cs = CloudSyncEngine.instance;
                return _settingCard(
                  title: '云端同步 (Cloudflare)',
                  subtitle: cs.enabled
                      ? cs.status
                      : '多端同步短剧/漫剧播放进度、已看集数与收藏记录',
                  child: Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    children: [
                      TvActionButton(
                        compact: true,
                        icon: LucideIcons.cloud,
                        label: cs.enabled ? '同步配置与设备' : '配置云端同步',
                        onKeyEvent: _leftToRail,
                        onPressed: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => const CloudSyncPage(),
                          ),
                        ),
                      ),
                      if (cs.enabled)
                        TvActionButton(
                          compact: true,
                          icon: LucideIcons.refresh_cw,
                          label: cs.busy ? '正在同步…' : '立即同步',
                          onPressed: cs.busy
                              ? null
                              : () => unawaited(cs.syncNow()),
                        ),
                    ],
                  ),
                );
              },
            ),
            const SizedBox(height: 18),
            _settingCard(
              title: '网络与本地服务',
              subtitle: '如果片单加载失败，可在服务面板查看核心状态或配置代理',
              child: Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  TvActionButton(
                    compact: true,
                    icon: LucideIcons.server,
                    label: '本地服务状态',
                    onKeyEvent: _leftToRail,
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const ApiServicePage(),
                      ),
                    ),
                  ),
                  TvActionButton(
                    compact: true,
                    icon: LucideIcons.globe,
                    label: '网络代理设置',
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const ProxySettingsPage(),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 18),
            _settingCard(
              title: '关于与退出',
              subtitle: '什锦铺 TV 剧场版 · 版本 ${AppBuildInfo.version}',
              child: Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  TvActionButton(
                    compact: true,
                    primary: true,
                    icon: LucideIcons.power,
                    label: '退出应用',
                    onKeyEvent: _leftToRail,
                    onPressed: () => (widget.onExitApp ?? SystemNavigator.pop)(),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _settingCard({
    required String title,
    required String subtitle,
    required Widget child,
  }) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: TvPalette.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: TvPalette.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              color: TvPalette.textPrimary,
              fontSize: 20,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            subtitle,
            style: const TextStyle(
              color: TvPalette.textSecondary,
              fontSize: 15,
            ),
          ),
          const SizedBox(height: 16),
          child,
        ],
      ),
    );
  }
}
