import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../models/media_item.dart';
import '../services/api_client.dart';
import '../services/search_history_store.dart';
import '../services/user_facing_error.dart';
import 'tv_focus_widgets.dart';

/// 电视端极简短剧 / 漫剧搜索视图（兼容电视输入法 + 遥控器顺畅选历史）。
class TvSearchView extends StatefulWidget {
  const TvSearchView({
    super.key,
    required this.onOpenItem,
    this.onRequestLeftRail,
    this.entryFocusNode,
  });

  final ValueChanged<MediaItem> onOpenItem;
  final VoidCallback? onRequestLeftRail;
  final FocusNode? entryFocusNode;

  @override
  State<TvSearchView> createState() => _TvSearchViewState();
}

class _TvSearchViewState extends State<TvSearchView> {
  static const _quickKeywords = <String>[
    '重生',
    '逆袭',
    '都市',
    '古装',
    '悬疑',
    '玄幻',
    '甜宠',
    '战神',
  ];

  final TextEditingController _controller = TextEditingController();
  late final FocusNode _ownedInputFocus = FocusNode(
    debugLabel: 'tv-search-input',
    onKeyEvent: _handleInputKey,
  );
  FocusNode get _inputFocus => widget.entryFocusNode ?? _ownedInputFocus;
  final FocusNode _searchBtnFocus = FocusNode(debugLabel: 'tv-search-btn');
  final FocusNode _firstHistoryFocus = FocusNode(
    debugLabel: 'tv-search-first-history',
  );
  final FocusNode _firstQuickFocus = FocusNode(
    debugLabel: 'tv-search-first-quick',
  );
  final FocusNode _firstResultFocus = FocusNode(
    debugLabel: 'tv-search-first-result',
  );

  bool _inputFocused = false;
  List<String> _history = const [];
  List<MediaItem> _results = const [];
  bool _loading = false;
  String? _error;
  String _lastQuery = '';

  @override
  void initState() {
    super.initState();
    if (widget.entryFocusNode != null) {
      widget.entryFocusNode!.onKeyEvent = _handleInputKey;
    }
    _inputFocus.addListener(_onInputFocusChanged);
    unawaited(_loadHistory());
  }

  @override
  void dispose() {
    _inputFocus.removeListener(_onInputFocusChanged);
    if (widget.entryFocusNode != null) {
      widget.entryFocusNode!.onKeyEvent = null;
    }
    _controller.dispose();
    _ownedInputFocus.dispose();
    _searchBtnFocus.dispose();
    _firstHistoryFocus.dispose();
    _firstQuickFocus.dispose();
    _firstResultFocus.dispose();
    super.dispose();
  }

  void _onInputFocusChanged() {
    if (mounted && _inputFocused != _inputFocus.hasFocus) {
      setState(() => _inputFocused = _inputFocus.hasFocus);
    }
  }

  Future<void> _loadHistory() async {
    try {
      final list = await SearchHistoryStore.instance.load();
      if (mounted) setState(() => _history = list.take(12).toList());
    } catch (_) {}
  }

  Future<void> _clearHistory() async {
    try {
      await SearchHistoryStore.instance.clear();
      if (mounted) {
        setState(() => _history = const []);
        _inputFocus.requestFocus();
      }
    } catch (_) {}
  }

  FocusNode? _bestLowerFocusTarget() {
    if (_history.isNotEmpty) return _firstHistoryFocus;
    if (_results.isNotEmpty) return _firstResultFocus;
    if (_lastQuery.isEmpty) return _firstQuickFocus;
    return null;
  }

  void _focusDownFromTopBar() {
    SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
    final target = _bestLowerFocusTarget();
    if (target != null) {
      target.requestFocus();
    }
  }

  KeyEventResult _handleInputKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;

    if (key == LogicalKeyboardKey.arrowDown) {
      _focusDownFromTopBar();
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.arrowLeft) {
      final sel = _controller.selection;
      final atStart =
          _controller.text.isEmpty ||
          !sel.isValid ||
          (sel.isCollapsed && sel.baseOffset <= 0);
      if (atStart && widget.onRequestLeftRail != null) {
        SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
        widget.onRequestLeftRail!();
        return KeyEventResult.handled;
      }
    }

    if (key == LogicalKeyboardKey.arrowRight) {
      final sel = _controller.selection;
      final atEnd =
          _controller.text.isEmpty ||
          !sel.isValid ||
          (sel.isCollapsed && sel.baseOffset >= _controller.text.length);
      if (atEnd) {
        SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
        _searchBtnFocus.requestFocus();
        return KeyEventResult.handled;
      }
    }

    if (key == LogicalKeyboardKey.select) {
      // 遥控器 OK 键主动呼出系统电视输入法
      SystemChannels.textInput.invokeMethod<void>('TextInput.show');
      return KeyEventResult.handled;
    }

    return KeyEventResult.ignored;
  }

  Future<void> _search(String rawQuery) async {
    final query = rawQuery.trim();
    if (query.isEmpty) return;
    SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
    _controller.text = query;
    setState(() {
      _loading = true;
      _error = null;
      _lastQuery = query;
    });

    try {
      unawaited(
        SearchHistoryStore.instance.add(query).then((_) {
          if (mounted) unawaited(_loadHistory());
        }),
      );
      final tabs = await ApiClient.instance.searchTabs(query);
      if (!mounted) return;
      final seen = <String>{};
      final items = <MediaItem>[];
      for (final tab in tabs) {
        for (final item in tab.items) {
          if (!isVideoKind(item.kind)) continue;
          final key = '${item.kind}:${item.seriesId ?? item.id}';
          if (seen.add(key)) {
            items.add(item);
          }
        }
      }
      setState(() {
        _results = items;
        _loading = false;
      });
      if (items.isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _firstResultFocus.requestFocus();
        });
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = userFacingError(error);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(32, 24, 32, 20),
      child: FocusTraversalGroup(
        policy: ReadingOrderTraversalPolicy(),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(
              children: [
                Text(
                  '搜索短剧 / 漫剧',
                  style: TextStyle(
                    color: TvPalette.textPrimary,
                    fontSize: 28,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                SizedBox(width: 16),
                Expanded(
                  child: Text(
                    '聚焦输入框可调起输入法 · 按 ↓ 选择历史或热门词',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: TvPalette.textMuted, fontSize: 14),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 18),
            // 常驻挂载的 TextField，保证搜狗/系统电视输入法正常弹出；
            // 同时通过 FocusNode.onKeyEvent 拦截 ↓ 和 → 防止焦点被锁死。
            Row(
              children: [
                Expanded(
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 130),
                    decoration: BoxDecoration(
                      color: _inputFocused
                          ? TvPalette.surfaceElevated
                          : TvPalette.surface,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: _inputFocused
                            ? TvPalette.accent
                            : TvPalette.border,
                        width: _inputFocused ? 2.5 : 1.5,
                      ),
                      boxShadow: _inputFocused
                          ? const [
                              BoxShadow(
                                color: TvPalette.focusGlow,
                                blurRadius: 16,
                                spreadRadius: 1,
                              ),
                            ]
                          : null,
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 18),
                    child: TextField(
                      controller: _controller,
                      focusNode: _inputFocus,
                      style: const TextStyle(
                        color: TvPalette.textPrimary,
                        fontSize: 18,
                      ),
                      textInputAction: TextInputAction.search,
                      onSubmitted: (value) => unawaited(_search(value)),
                      decoration: InputDecoration(
                        border: InputBorder.none,
                        hintText: '输入剧名关键词，按确认键搜索',
                        hintStyle: const TextStyle(
                          color: TvPalette.textMuted,
                          fontSize: 17,
                        ),
                        icon: Icon(
                          LucideIcons.search,
                          color: _inputFocused
                              ? TvPalette.accent
                              : TvPalette.textSecondary,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 14),
                Focus(
                  skipTraversal: true,
                  onKeyEvent: (_, event) {
                    if (event is KeyDownEvent &&
                        event.logicalKey == LogicalKeyboardKey.arrowDown) {
                      _focusDownFromTopBar();
                      return KeyEventResult.handled;
                    }
                    return KeyEventResult.ignored;
                  },
                  child: TvActionButton(
                    focusNode: _searchBtnFocus,
                    primary: true,
                    icon: LucideIcons.search,
                    label: '搜索',
                    onPressed: () => unawaited(_search(_controller.text)),
                  ),
                ),
                const SizedBox(width: 10),
                Focus(
                  skipTraversal: true,
                  onKeyEvent: (_, event) {
                    if (event is KeyDownEvent &&
                        event.logicalKey == LogicalKeyboardKey.arrowDown) {
                      _focusDownFromTopBar();
                      return KeyEventResult.handled;
                    }
                    return KeyEventResult.ignored;
                  },
                  child: TvActionButton(
                    icon: LucideIcons.x,
                    label: '清空',
                    onPressed: () {
                      _controller.clear();
                      setState(() {
                        _results = const [];
                        _lastQuery = '';
                        _error = null;
                      });
                    },
                  ),
                ),
              ],
            ),
            if (_history.isNotEmpty) ...[
              const SizedBox(height: 18),
              Row(
                children: [
                  const Text(
                    '最近搜索',
                    style: TextStyle(
                      color: TvPalette.textSecondary,
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 14),
                  TvActionButton(
                    compact: true,
                    icon: Icons.delete_outline,
                    label: '清空历史',
                    onPressed: () => unawaited(_clearHistory()),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 12,
                runSpacing: 10,
                children: [
                  for (var i = 0; i < _history.length; i++)
                    TvActionButton(
                      focusNode: i == 0 ? _firstHistoryFocus : null,
                      compact: true,
                      label: _history[i],
                      onKeyEvent: i == 0 ? _leftToRailKey : null,
                      onPressed: () => unawaited(_search(_history[i])),
                    ),
                ],
              ),
            ],
            const SizedBox(height: 18),
            Expanded(child: _buildResults()),
          ],
        ),
      ),
    );
  }

  Widget _buildResults() {
    if (_loading) {
      return const Center(
        child: CircularProgressIndicator(color: TvPalette.accent),
      );
    }
    if (_error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '搜索失败：$_error',
              style: const TextStyle(
                color: TvPalette.textSecondary,
                fontSize: 17,
              ),
            ),
            const SizedBox(height: 16),
            TvActionButton(
              primary: true,
              label: '重试',
              onPressed: () => unawaited(_search(_lastQuery)),
            ),
          ],
        ),
      );
    }
    if (_lastQuery.isEmpty) {
      return SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '热门题材快捷搜',
              style: TextStyle(
                color: TvPalette.textSecondary,
                fontSize: 16,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                for (var i = 0; i < _quickKeywords.length; i++)
                  TvActionButton(
                    focusNode: i == 0 ? _firstQuickFocus : null,
                    compact: true,
                    icon: LucideIcons.flame,
                    label: _quickKeywords[i],
                    onKeyEvent: i == 0 ? _leftToRailKey : null,
                    onPressed: () => unawaited(_search(_quickKeywords[i])),
                  ),
              ],
            ),
          ],
        ),
      );
    }
    if (_results.isEmpty) {
      return Center(
        child: Text(
          '未找到与「$_lastQuery」相关的短剧或漫剧',
          style: const TextStyle(color: TvPalette.textSecondary, fontSize: 18),
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final cols = (constraints.maxWidth / 220).floor().clamp(3, 5);
        return GridView.builder(
          padding: const EdgeInsets.only(top: 6, bottom: 24, right: 6),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: cols,
            crossAxisSpacing: 20,
            mainAxisSpacing: 22,
            childAspectRatio: 0.64,
          ),
          itemCount: _results.length,
          itemBuilder: (context, index) {
            final item = _results[index];
            final isManju = item.kind == 'manju';
            return TvPosterCard(
              focusNode: index == 0 ? _firstResultFocus : null,
              title: item.title,
              coverUrl: item.cover,
              subtitle: item.ep.isNotEmpty
                  ? item.ep
                  : (item.categories.isNotEmpty
                        ? item.categories.take(2).join(' · ')
                        : item.badge),
              badge: isManju ? '漫剧' : '短剧',
              isManju: isManju,
              onKeyEvent: index % cols == 0 ? _leftToRailKey : null,
              onTap: () => widget.onOpenItem(item),
            );
          },
        );
      },
    );
  }

  KeyEventResult _leftToRailKey(FocusNode _, KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.arrowLeft &&
        widget.onRequestLeftRail != null) {
      widget.onRequestLeftRail!();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }
}
