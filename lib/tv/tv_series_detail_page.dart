import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../models/media_item.dart';
import '../models/series_detail.dart';
import '../pages/player_page.dart';
import '../services/api_client.dart';
import '../services/library_store.dart';
import '../services/media_history_store.dart';
import '../services/shelf_store.dart';
import '../services/user_facing_error.dart';
import 'tv_focus_widgets.dart';

/// 电视端极简剧集详情与遥控选集页。
class TvSeriesDetailPage extends StatefulWidget {
  const TvSeriesDetailPage({
    super.key,
    required this.seriesId,
    this.kind = 'video',
    this.title = '',
    this.cover = '',
    this.intro = '',
  });

  final String seriesId;
  final String kind;
  final String title;
  final String cover;
  final String intro;

  @override
  State<TvSeriesDetailPage> createState() => _TvSeriesDetailPageState();
}

class _TvSeriesDetailPageState extends State<TvSeriesDetailPage> {
  static const int _pageSize = 30;

  SeriesDetail _detail = SeriesDetail.empty;
  List<Chapter> _episodes = const [];
  Set<String> _watchedIds = const {};
  int _resumeIndex = 0;
  bool _hasProgress = false;
  int _selectedGroup = 0;

  bool _loading = true;
  String? _error;
  bool _inShelf = false;
  final FocusNode _playBtnFocus = FocusNode(debugLabel: 'tv-detail-play');

  @override
  void initState() {
    super.initState();
    _inShelf = ShelfStore.instance.contains(widget.kind, widget.seriesId);
    ShelfStore.instance.listenable.addListener(_syncShelf);
    unawaited(_loadAll());
  }

  @override
  void dispose() {
    ShelfStore.instance.listenable.removeListener(_syncShelf);
    _playBtnFocus.dispose();
    super.dispose();
  }

  void _syncShelf() {
    if (!mounted) return;
    final next = ShelfStore.instance.contains(widget.kind, widget.seriesId);
    if (next != _inShelf) {
      setState(() => _inShelf = next);
    }
  }

  String get _displayTitle {
    if (_detail.title.trim().isNotEmpty) return _detail.title.trim();
    if (widget.title.trim().isNotEmpty) return widget.title.trim();
    return '短剧详情';
  }

  String get _displayCover {
    if (_detail.cover.trim().isNotEmpty) return _detail.cover.trim();
    return widget.cover.trim();
  }

  String get _displayIntro {
    if (_detail.intro.trim().isNotEmpty) return _detail.intro.trim();
    return widget.intro.trim();
  }

  Future<void> _loadAll() async {
    setState(() {
      _loading = true;
      _error = null;
    });

    final tab = widget.kind == 'manju' ? '漫剧' : '短剧';
    final detailFuture = ApiClient.instance
        .seriesDetail(widget.seriesId)
        .catchError((Object _) => SeriesDetail.empty);
    final dirFuture = ApiClient.instance.directoryChapters(
      widget.seriesId,
      tab: tab,
    );
    final historyFuture = scopedHistoryStore(
      LibraryStore.instance,
      widget.kind,
    ).historyEntry(widget.seriesId).catchError((Object _) => null);
    final watchedFuture = LibraryStore.instance
        .watchedEpisodeIds(widget.seriesId)
        .catchError((Object _) => <String>{});

    try {
      final results = await Future.wait<Object?>([
        detailFuture,
        dirFuture,
        historyFuture,
        watchedFuture,
      ]);
      if (!mounted) return;

      final detail = results[0] as SeriesDetail;
      final volumes = results[1] as List<List<Chapter>>;
      final history = results[2] as Map<String, dynamic>?;
      final watched = results[3] as Set<String>;

      final flatEpisodes = <Chapter>[for (final volume in volumes) ...volume];

      var resumeIndex = 0;
      var hasProgress = false;
      if (history != null && flatEpisodes.isNotEmpty) {
        final savedEp = (history['episode'] as num?)?.toInt();
        final savedChapterId = history['chapterId']?.toString() ?? '';
        if (savedChapterId.isNotEmpty) {
          final byId = flatEpisodes.indexWhere(
            (e) => e.itemId == savedChapterId,
          );
          if (byId >= 0) {
            resumeIndex = byId;
            hasProgress = true;
          }
        }
        if (!hasProgress && savedEp != null && savedEp >= 0) {
          resumeIndex = savedEp.clamp(0, flatEpisodes.length - 1);
          hasProgress = true;
        }
      }

      setState(() {
        _detail = detail;
        _episodes = flatEpisodes;
        _watchedIds = watched;
        _resumeIndex = resumeIndex;
        _hasProgress = hasProgress;
        _selectedGroup = resumeIndex ~/ _pageSize;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = userFacingError(error);
      });
    }
  }

  Future<void> _toggleShelf() async {
    final item = MediaItem(
      id: widget.seriesId,
      seriesId: widget.seriesId,
      title: _displayTitle,
      cover: _displayCover,
      author: '',
      badge: widget.kind == 'manju' ? '漫剧' : '短剧',
      ep: _episodes.isNotEmpty ? '全${_episodes.length}集' : '',
      kind: widget.kind,
      intro: _displayIntro,
      categories: _detail.categories,
    );
    await ShelfStore.instance.toggle(item);
    if (!mounted) return;
    _syncShelf();
  }

  Future<void> _playAt(int index) async {
    if (_episodes.isEmpty) return;
    final clamped = index.clamp(0, _episodes.length - 1);
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PlayerPage(
          bookId: widget.seriesId,
          kind: widget.kind,
          title: _displayTitle,
          cover: _displayCover,
          eps: _episodes,
          startIndex: clamped,
          initialSeriesDetail: _detail,
          shortSeries: true,
          openFullScreen: true,
        ),
      ),
    );
    if (!mounted) return;
    // 从播放页返回后刷新上次观看进度与已看标记，并自动把焦点还给「继续播放」按钮
    await _refreshProgressOnly();
    if (mounted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _playBtnFocus.canRequestFocus) {
          _playBtnFocus.requestFocus();
        }
      });
    }
  }

  Future<void> _refreshProgressOnly() async {
    try {
      final history = await scopedHistoryStore(
        LibraryStore.instance,
        widget.kind,
      ).historyEntry(widget.seriesId);
      final watched = await LibraryStore.instance.watchedEpisodeIds(
        widget.seriesId,
      );
      if (!mounted) return;
      var resumeIndex = _resumeIndex;
      var hasProgress = _hasProgress;
      if (history != null && _episodes.isNotEmpty) {
        final savedChapterId = history['chapterId']?.toString() ?? '';
        final byId = savedChapterId.isEmpty
            ? -1
            : _episodes.indexWhere((e) => e.itemId == savedChapterId);
        if (byId >= 0) {
          resumeIndex = byId;
          hasProgress = true;
        } else {
          final savedEp = (history['episode'] as num?)?.toInt();
          if (savedEp != null && savedEp >= 0) {
            resumeIndex = savedEp.clamp(0, _episodes.length - 1);
            hasProgress = true;
          }
        }
      }
      setState(() {
        _watchedIds = watched;
        _resumeIndex = resumeIndex;
        _hasProgress = hasProgress;
      });
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final coverUrl = _displayCover.isEmpty
        ? ''
        : ApiClient.instance.absoluteUrl(_displayCover);
    final total = _episodes.length;
    final groupCount = total == 0 ? 0 : (total + _pageSize - 1) ~/ _pageSize;
    final currentGroup = groupCount == 0
        ? 0
        : _selectedGroup.clamp(0, groupCount - 1);
    final startIdx = currentGroup * _pageSize;
    final endIdx = total == 0 ? 0 : (startIdx + _pageSize).clamp(0, total);

    return Theme(
      data: ThemeData.dark(useMaterial3: true),
      child: Scaffold(
        backgroundColor: TvPalette.bg,
        body: SafeArea(
          child: FocusTraversalGroup(
            policy: ReadingOrderTraversalPolicy(),
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 28),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // 顶部详情区：左侧海报 + 右侧简介与大号操作按钮
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(16),
                        child: Container(
                          width: 190,
                          height: 256,
                          color: TvPalette.surface,
                          child: coverUrl.isNotEmpty
                              ? CachedNetworkImage(
                                  imageUrl: coverUrl,
                                  fit: BoxFit.cover,
                                  errorWidget: (_, _, _) => const Icon(
                                    Icons.movie_outlined,
                                    size: 48,
                                    color: TvPalette.textMuted,
                                  ),
                                )
                              : const Icon(
                                  Icons.movie_outlined,
                                  size: 48,
                                  color: TvPalette.textMuted,
                                ),
                        ),
                      ),
                      const SizedBox(width: 32),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 4,
                                  ),
                                  decoration: BoxDecoration(
                                    color: widget.kind == 'manju'
                                        ? TvPalette.badgeManju
                                        : TvPalette.badgeDrama,
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    widget.kind == 'manju' ? '漫剧' : '短剧',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                                if (total > 0) ...[
                                  const SizedBox(width: 12),
                                  Text(
                                    '共 $total 集',
                                    style: const TextStyle(
                                      color: TvPalette.textSecondary,
                                      fontSize: 16,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ],
                                for (final cat in _detail.categories.take(
                                  3,
                                )) ...[
                                  const SizedBox(width: 10),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 3,
                                    ),
                                    decoration: BoxDecoration(
                                      color: TvPalette.surface,
                                      borderRadius: BorderRadius.circular(6),
                                      border: Border.all(
                                        color: TvPalette.border,
                                      ),
                                    ),
                                    child: Text(
                                      cat,
                                      style: const TextStyle(
                                        color: TvPalette.textSecondary,
                                        fontSize: 13,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            const SizedBox(height: 14),
                            Text(
                              _displayTitle,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: TvPalette.textPrimary,
                                fontSize: 30,
                                fontWeight: FontWeight.w800,
                                height: 1.2,
                              ),
                            ),
                            const SizedBox(height: 12),
                            Text(
                              _displayIntro.isNotEmpty ? _displayIntro : '暂无简介',
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: TvPalette.textSecondary,
                                fontSize: 16,
                                height: 1.5,
                              ),
                            ),
                            const SizedBox(height: 22),
                            Wrap(
                              spacing: 16,
                              runSpacing: 12,
                              children: [
                                TvActionButton(
                                  focusNode: _playBtnFocus,
                                  autofocus: true,
                                  primary: true,
                                  icon: LucideIcons.play,
                                  label: _hasProgress && total > 0
                                      ? '继续播放 · 第 ${_resumeIndex + 1} 集'
                                      : '立即播放',
                                  onPressed: total > 0
                                      ? () => unawaited(_playAt(_resumeIndex))
                                      : null,
                                ),
                                TvActionButton(
                                  icon: _inShelf
                                      ? LucideIcons.heart_off
                                      : LucideIcons.heart,
                                  selected: _inShelf,
                                  label: _inShelf ? '已收藏' : '加入收藏',
                                  onPressed: () => unawaited(_toggleShelf()),
                                ),
                                TvActionButton(
                                  icon: LucideIcons.arrow_left,
                                  label: '返回',
                                  onPressed: () => Navigator.of(context).pop(),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 32),
                  // 选集区块
                  Row(
                    children: [
                      const Text(
                        '选集',
                        style: TextStyle(
                          color: TvPalette.textPrimary,
                          fontSize: 22,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(width: 16),
                      if (groupCount > 1)
                        Expanded(
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              children: [
                                for (var g = 0; g < groupCount; g++) ...[
                                  Padding(
                                    padding: const EdgeInsets.only(right: 10),
                                    child: TvActionButton(
                                      compact: true,
                                      selected: g == currentGroup,
                                      label:
                                          '${g * _pageSize + 1}-${((g + 1) * _pageSize).clamp(1, total)}',
                                      onFocusChange: (focused) {
                                        if (focused && _selectedGroup != g) {
                                          setState(() => _selectedGroup = g);
                                        }
                                      },
                                      onPressed: () =>
                                          setState(() => _selectedGroup = g),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  if (_loading)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 48),
                      child: Center(
                        child: CircularProgressIndicator(
                          color: TvPalette.accent,
                        ),
                      ),
                    )
                  else if (_error != null)
                    Container(
                      padding: const EdgeInsets.all(24),
                      decoration: BoxDecoration(
                        color: TvPalette.surface,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              '目录加载失败：$_error',
                              style: const TextStyle(
                                color: TvPalette.textSecondary,
                                fontSize: 16,
                              ),
                            ),
                          ),
                          const SizedBox(width: 16),
                          TvActionButton(
                            primary: true,
                            label: '重试',
                            onPressed: () => unawaited(_loadAll()),
                          ),
                        ],
                      ),
                    )
                  else if (total == 0)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 32),
                      child: Text(
                        '暂无可播放集数',
                        style: TextStyle(
                          color: TvPalette.textSecondary,
                          fontSize: 16,
                        ),
                      ),
                    )
                  else
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final cols = (constraints.maxWidth / 108).floor().clamp(
                          6,
                          10,
                        );
                        return GridView.builder(
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          gridDelegate:
                              SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: cols,
                                crossAxisSpacing: 12,
                                mainAxisSpacing: 12,
                                childAspectRatio: 1.9,
                              ),
                          itemCount: endIdx - startIdx,
                          itemBuilder: (context, localIdx) {
                            final epIndex = startIdx + localIdx;
                            final ep = _episodes[epIndex];
                            final isCurrent =
                                _hasProgress && epIndex == _resumeIndex;
                            final watched = _watchedIds.contains(ep.itemId);
                            return TvFocusable(
                              onActivate: () => unawaited(_playAt(epIndex)),
                              borderRadius: BorderRadius.circular(12),
                              focusScale: 1.06,
                              builder: (context, focused) {
                                return Container(
                                  alignment: Alignment.center,
                                  decoration: BoxDecoration(
                                    color: isCurrent
                                        ? TvPalette.accentSoft
                                        : (focused
                                              ? TvPalette.surfaceElevated
                                              : TvPalette.surface),
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(
                                      color: isCurrent
                                          ? TvPalette.accent
                                          : TvPalette.border,
                                      width: isCurrent ? 1.5 : 1,
                                    ),
                                  ),
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Text(
                                        '第 ${epIndex + 1} 集',
                                        style: TextStyle(
                                          color: isCurrent || focused
                                              ? TvPalette.textPrimary
                                              : (watched
                                                    ? TvPalette.textMuted
                                                    : TvPalette.textSecondary),
                                          fontSize: 16,
                                          fontWeight: isCurrent || focused
                                              ? FontWeight.w700
                                              : FontWeight.w500,
                                        ),
                                      ),
                                      if (isCurrent)
                                        const Text(
                                          '上次看到',
                                          style: TextStyle(
                                            color: TvPalette.accent,
                                            fontSize: 11,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                    ],
                                  ),
                                );
                              },
                            );
                          },
                        );
                      },
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
