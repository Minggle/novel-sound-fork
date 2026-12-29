import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../models/media_item.dart';
import '../services/episode_source_cache.dart';
import '../services/native_player.dart';
import '../services/player_preferences.dart';
import 'tv_focus_widgets.dart';

/// 电视端播放器遥控器交互与大屏 HUD / 选集倍速菜单层。
class TvPlayerControlLayer extends StatefulWidget {
  const TvPlayerControlLayer({
    super.key,
    required this.child,
    required this.player,
    required this.title,
    required this.episodes,
    required this.currentIndex,
    required this.duration,
    required this.playing,
    required this.fillScreen,
    required this.qualityVariants,
    required this.currentQualityUrl,
    required this.onSelectEpisode,
    required this.onPlaybackRateChanged,
    required this.onQualitySelected,
    required this.onFillScreenChanged,
    this.initialRate = 1.0,
  });

  final Widget child;
  final NativePlayer? player;
  final String title;
  final List<Chapter> episodes;
  final int currentIndex;
  final Duration duration;
  final bool playing;
  final bool fillScreen;
  final List<EpisodeVariant> qualityVariants;
  final String? currentQualityUrl;
  final ValueChanged<int> onSelectEpisode;
  final Future<void> Function(double rate) onPlaybackRateChanged;
  final ValueChanged<EpisodeVariant> onQualitySelected;
  final ValueChanged<bool> onFillScreenChanged;
  final double initialRate;

  @override
  State<TvPlayerControlLayer> createState() => _TvPlayerControlLayerState();
}

class _TvPlayerControlLayerState extends State<TvPlayerControlLayer> {
  static const _rates = <double>[0.75, 1.0, 1.25, 1.5, 2.0];
  static const _seekStep = Duration(seconds: 10);
  static const _fastSeekStep = Duration(seconds: 15);
  static const _seekCommitDelay = Duration(milliseconds: 350);
  static const _okLongPressDuration = Duration(milliseconds: 450);
  static const _episodeGroupSize = 30;

  final FocusNode _rootFocus = FocusNode(debugLabel: 'tv-player-root');

  bool _hudVisible = false;
  bool _menuOpen = false;
  DateTime? _menuClosedAt;
  int _menuTab = 1; // 0: 选集, 1: 倍速, 2: 清晰度/画面
  int _episodeGroup = 0;
  double _rate = 1.0;
  Duration _position = Duration.zero;
  Duration? _pendingSeekTarget;
  int _seekStreak = 0;
  String? _statusBanner;
  bool _okPressed = false;
  bool _okLongPressFired = false;

  StreamSubscription<Duration>? _posSub;
  Timer? _hudTimer;
  Timer? _bannerTimer;
  Timer? _seekCommitTimer;
  Timer? _okLongPressTimer;

  @override
  void initState() {
    super.initState();
    _rate = widget.initialRate;
    _attachPlayer(widget.player);
    unawaited(_syncSavedRate());
  }

  Future<void> _syncSavedRate() async {
    try {
      final saved = await PlayerPreferences.loadPlaybackRate();
      if (mounted && (saved - _rate).abs() >= 0.01) {
        setState(() => _rate = saved);
      }
    } catch (_) {}
  }

  @override
  void didUpdateWidget(covariant TvPlayerControlLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.player != widget.player) {
      _attachPlayer(widget.player);
    }
  }

  @override
  void dispose() {
    _posSub?.cancel();
    _hudTimer?.cancel();
    _bannerTimer?.cancel();
    _seekCommitTimer?.cancel();
    _okLongPressTimer?.cancel();
    _rootFocus.dispose();
    super.dispose();
  }

  void _attachPlayer(NativePlayer? player) {
    _posSub?.cancel();
    _posSub = null;
    if (player == null) return;
    _position = player.position;
    _posSub = player.positionStream.listen((pos) {
      if (mounted && (_hudVisible || _menuOpen)) {
        setState(() => _position = pos);
      } else {
        _position = pos;
      }
    });
  }

  void _revealHud() {
    if (!mounted) return;
    setState(() => _hudVisible = true);
    _scheduleHudHide();
  }

  void _scheduleHudHide() {
    _hudTimer?.cancel();
    if (_menuOpen) return;
    _hudTimer = Timer(const Duration(seconds: 4), () {
      if (mounted && !_menuOpen) {
        setState(() => _hudVisible = false);
      }
    });
  }

  void _showBanner(String text) {
    _bannerTimer?.cancel();
    if (!mounted) return;
    setState(() => _statusBanner = text);
    _bannerTimer = Timer(const Duration(milliseconds: 1800), () {
      if (mounted) setState(() => _statusBanner = null);
    });
  }

  Future<void> _togglePlayPause() async {
    final player = widget.player;
    if (player == null) return;
    if (widget.playing || player.playWhenReady) {
      await player.pause();
      _showBanner('已暂停');
    } else {
      await player.play();
      _showBanner('继续播放');
    }
    _revealHud();
  }

  void _queueSeekBy(bool forward) {
    final player = widget.player;
    if (player == null) return;
    final total = widget.duration > Duration.zero
        ? widget.duration
        : player.duration;
    _seekStreak = (_seekCommitTimer?.isActive ?? false) ? _seekStreak + 1 : 1;
    final step = _seekStreak >= 3 ? _fastSeekStep : _seekStep;
    final delta = forward ? step : -step;
    final base = _pendingSeekTarget ?? player.position;
    var target = base + delta;
    if (target < Duration.zero) target = Duration.zero;
    if (total > Duration.zero && target > total) target = total;

    _pendingSeekTarget = target;
    if (mounted) {
      setState(() => _position = target);
    }
    final label = forward ? '快进至' : '快退至';
    _showBanner('$label ${_formatDuration(target)}');
    _revealHud();

    _seekCommitTimer?.cancel();
    _seekCommitTimer = Timer(_seekCommitDelay, () {
      final commitTarget = _pendingSeekTarget;
      _pendingSeekTarget = null;
      _seekStreak = 0;
      if (commitTarget != null && mounted) {
        unawaited(player.seek(commitTarget));
      }
    });
  }

  void _stepEpisode(int delta) {
    final target = widget.currentIndex + delta;
    if (target < 0) {
      _showBanner('已经是第 1 集了');
      return;
    }
    if (target >= widget.episodes.length) {
      _showBanner('已经是最后一集了');
      return;
    }
    widget.onSelectEpisode(target);
  }

  void _openMenu({int tab = 1}) {
    _hudTimer?.cancel();
    setState(() {
      _menuOpen = true;
      _menuTab = tab;
      _episodeGroup = widget.currentIndex ~/ _episodeGroupSize;
      _hudVisible = true;
    });
  }

  void _closeMenu() {
    _menuClosedAt = DateTime.now();
    setState(() {
      _menuOpen = false;
      _hudVisible = false;
    });
    _rootFocus.requestFocus();
  }

  bool _matchMenuKey(LogicalKeyboardKey key) =>
      key == LogicalKeyboardKey.contextMenu ||
      key == LogicalKeyboardKey.settings ||
      key == LogicalKeyboardKey.info ||
      key == LogicalKeyboardKey.guide ||
      key == LogicalKeyboardKey.keyM;

  bool _isOkKey(LogicalKeyboardKey key) =>
      key == LogicalKeyboardKey.select ||
      key == LogicalKeyboardKey.enter ||
      key == LogicalKeyboardKey.numpadEnter ||
      key == LogicalKeyboardKey.space ||
      key == LogicalKeyboardKey.gameButtonA;

  bool get _canPopRoute {
    if (_menuOpen) return false;
    final closedAt = _menuClosedAt;
    if (closedAt != null &&
        DateTime.now().difference(closedAt) <
            const Duration(milliseconds: 400)) {
      return false;
    }
    return true;
  }

  KeyEventResult _handleRootKey(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;

    // 兼容长按 OK 键呼出菜单：需要处理 KeyUpEvent 以区分短按暂停 vs 长按菜单
    if (!_menuOpen && _isOkKey(key)) {
      if (event is KeyDownEvent) {
        _okPressed = true;
        _okLongPressFired = false;
        _okLongPressTimer?.cancel();
        _okLongPressTimer = Timer(_okLongPressDuration, () {
          if (mounted && _okPressed && !_menuOpen) {
            _okLongPressFired = true;
            _openMenu(tab: 0);
          }
        });
        return KeyEventResult.handled;
      }
      if (event is KeyRepeatEvent) {
        return KeyEventResult.handled;
      }
      if (event is KeyUpEvent) {
        _okLongPressTimer?.cancel();
        final shouldToggle = _okPressed && !_okLongPressFired;
        _okPressed = false;
        _okLongPressFired = false;
        if (shouldToggle) {
          unawaited(_togglePlayPause());
        }
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }

    // 菜单开启时让菜单内部自由处理方向键与确认键；
    // Android 遥控器返回键（goBack）交由外层 PopScope 统一处理，避免先关菜单后被
    // 紧随而来的 popRoute 二次触发直接退出播放页。
    if (_menuOpen) {
      if (key == LogicalKeyboardKey.escape || _matchMenuKey(key)) {
        if (event is KeyDownEvent) {
          _closeMenu();
        }
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    if (key == LogicalKeyboardKey.mediaPlayPause) {
      if (event is KeyDownEvent) {
        unawaited(_togglePlayPause());
      }
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.mediaPlay) {
      if (event is KeyDownEvent) {
        unawaited(widget.player?.play());
        _showBanner('继续播放');
        _revealHud();
      }
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.mediaPause) {
      if (event is KeyDownEvent) {
        unawaited(widget.player?.pause());
        _showBanner('已暂停');
        _revealHud();
      }
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.mediaRewind) {
      _queueSeekBy(false);
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.mediaFastForward) {
      _queueSeekBy(true);
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.channelUp ||
        key == LogicalKeyboardKey.pageUp) {
      if (event is KeyDownEvent) {
        _stepEpisode(-1);
      }
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.channelDown ||
        key == LogicalKeyboardKey.pageDown) {
      if (event is KeyDownEvent) {
        _stepEpisode(1);
      }
      return KeyEventResult.handled;
    }

    if (_matchMenuKey(key)) {
      if (event is KeyDownEvent) {
        _openMenu(tab: 1);
      }
      return KeyEventResult.handled;
    }

    return KeyEventResult.ignored;
  }

  String _formatDuration(Duration d) {
    final totalSec = d.inSeconds.clamp(0, 86400);
    final h = totalSec ~/ 3600;
    final m = (totalSec % 3600) ~/ 60;
    final s = totalSec % 60;
    if (h > 0) {
      return '${h.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
    }
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final total = widget.duration > Duration.zero
        ? widget.duration
        : (widget.player?.duration ?? Duration.zero);
    final progress = total.inMilliseconds > 0
        ? (_position.inMilliseconds / total.inMilliseconds).clamp(0.0, 1.0)
        : 0.0;

    return PopScope<Object?>(
      canPop: _canPopRoute,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _menuOpen) {
          _closeMenu();
        }
      },
      child: Focus(
        focusNode: _rootFocus,
        autofocus: true,
        onKeyEvent: _handleRootKey,
        child: Material(
          color: Colors.black,
          child: Stack(
            fit: StackFit.expand,
            children: [
              ExcludeFocus(child: widget.child),
              // 中央状态提示胶囊（快进/快退/暂停/切集反馈）
              if (_statusBanner != null)
                Center(
                  child: IgnorePointer(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 24,
                        vertical: 14,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.78),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: TvPalette.accent.withValues(alpha: 0.8),
                          width: 1.5,
                        ),
                      ),
                      child: Text(
                        _statusBanner!,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ),
              // 顶部信息栏（HUD 可见时显示）
              if (_hudVisible && !_menuOpen)
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: IgnorePointer(
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(36, 24, 36, 32),
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Colors.black.withValues(alpha: 0.82),
                            Colors.transparent,
                          ],
                        ),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              '${widget.title} · 第 ${widget.currentIndex + 1} / ${widget.episodes.length} 集',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 22,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.55),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              '${_rate}x',
                              style: const TextStyle(
                                color: TvPalette.accent,
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              // 底部进度条与遥控操作提示（菜单未打开时）
              if (_hudVisible && !_menuOpen)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: IgnorePointer(
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(36, 36, 36, 26),
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.bottomCenter,
                          end: Alignment.topCenter,
                          colors: [
                            Colors.black.withValues(alpha: 0.88),
                            Colors.transparent,
                          ],
                        ),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Row(
                            children: [
                              Icon(
                                widget.playing
                                    ? LucideIcons.play
                                    : LucideIcons.pause,
                                color: Colors.white,
                                size: 20,
                              ),
                              const SizedBox(width: 12),
                              Text(
                                _formatDuration(_position),
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 16,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(width: 14),
                              Expanded(
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(4),
                                  child: LinearProgressIndicator(
                                    value: progress,
                                    minHeight: 7,
                                    backgroundColor: Colors.white24,
                                    valueColor:
                                        const AlwaysStoppedAnimation<Color>(
                                          TvPalette.accent,
                                        ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 14),
                              Text(
                                _formatDuration(total),
                                style: const TextStyle(
                                  color: Colors.white70,
                                  fontSize: 16,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          const Text(
                            '短按OK 暂停/播放 · 长按OK或菜单键 选集/倍速 · ←/→ 快退/快进 · ↑/↓ 上/下一集 · 返回 退出',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: Colors.white70,
                              fontSize: 13.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              // 遥控器底部选集 / 倍速 / 清晰度菜单面板
              if (_menuOpen) _buildRemoteMenu(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRemoteMenu() {
    return Positioned.fill(
      child: Container(
        color: Colors.black.withValues(alpha: 0.55),
        alignment: Alignment.bottomCenter,
        child: FocusScope(
          autofocus: true,
          child: Container(
            width: double.infinity,
            constraints: const BoxConstraints(maxHeight: 330),
            padding: const EdgeInsets.fromLTRB(32, 20, 32, 24),
            decoration: const BoxDecoration(
              color: TvPalette.railBg,
              borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
              border: Border(
                top: BorderSide(color: TvPalette.border, width: 1.5),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      TvActionButton(
                        autofocus: _menuTab == 1,
                        compact: true,
                        selected: _menuTab == 1,
                        icon: LucideIcons.gauge,
                        label: '倍速 (${_rate}x)',
                        onPressed: () => setState(() => _menuTab = 1),
                      ),
                      const SizedBox(width: 12),
                      TvActionButton(
                        autofocus: _menuTab == 2,
                        compact: true,
                        selected: _menuTab == 2,
                        icon: LucideIcons.sliders_horizontal,
                        label: '画面与清晰度',
                        onPressed: () => setState(() => _menuTab = 2),
                      ),
                      const SizedBox(width: 12),
                      TvActionButton(
                        autofocus: _menuTab == 0,
                        compact: true,
                        selected: _menuTab == 0,
                        icon: LucideIcons.list_video,
                        label: '选集 (${widget.episodes.length})',
                        onPressed: () => setState(() {
                          _menuTab = 0;
                          _episodeGroup =
                              widget.currentIndex ~/ _episodeGroupSize;
                        }),
                      ),
                      const SizedBox(width: 20),
                      TvActionButton(
                        compact: true,
                        icon: LucideIcons.skip_back,
                        label: '上一集',
                        onPressed: () {
                          _closeMenu();
                          _stepEpisode(-1);
                        },
                      ),
                      const SizedBox(width: 10),
                      TvActionButton(
                        compact: true,
                        icon: LucideIcons.skip_forward,
                        label: '下一集',
                        onPressed: () {
                          _closeMenu();
                          _stepEpisode(1);
                        },
                      ),
                      const SizedBox(width: 10),
                      TvActionButton(
                        compact: true,
                        icon: LucideIcons.x,
                        label: '关闭',
                        onPressed: _closeMenu,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 18),
                Expanded(child: _buildMenuTabContent()),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMenuTabContent() {
    if (_menuTab == 0) {
      final total = widget.episodes.length;
      final groupCount = total == 0
          ? 0
          : (total + _episodeGroupSize - 1) ~/ _episodeGroupSize;
      final currentGroup = groupCount == 0
          ? 0
          : _episodeGroup.clamp(0, groupCount - 1);
      final startIdx = currentGroup * _episodeGroupSize;
      final endIdx = total == 0
          ? 0
          : (startIdx + _episodeGroupSize).clamp(0, total);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (groupCount > 1) ...[
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (var g = 0; g < groupCount; g++)
                    Padding(
                      padding: const EdgeInsets.only(right: 10),
                      child: TvActionButton(
                        compact: true,
                        selected: g == currentGroup,
                        label:
                            '${g * _episodeGroupSize + 1}-${((g + 1) * _episodeGroupSize).clamp(1, total)}',
                        onPressed: () => setState(() => _episodeGroup = g),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 12),
          ],
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final cols = (constraints.maxWidth / 122).floor().clamp(4, 8);
                return GridView.builder(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: cols,
                    crossAxisSpacing: 12,
                    mainAxisSpacing: 12,
                    childAspectRatio: 2.2,
                  ),
                  itemCount: endIdx - startIdx,
                  itemBuilder: (context, localIdx) {
                    final epIndex = startIdx + localIdx;
                    final isCurrent = epIndex == widget.currentIndex;
                    return TvActionButton(
                      compact: true,
                      primary: isCurrent,
                      label: '第 ${epIndex + 1} 集',
                      onPressed: () {
                        _closeMenu();
                        widget.onSelectEpisode(epIndex);
                      },
                    );
                  },
                );
              },
            ),
          ),
        ],
      );
    }

    if (_menuTab == 1) {
      return Wrap(
        spacing: 14,
        runSpacing: 14,
        children: [
          for (final r in _rates)
            TvActionButton(
              selected: (_rate - r).abs() < 0.01,
              label: '${r}x',
              onPressed: () async {
                setState(() => _rate = r);
                await widget.onPlaybackRateChanged(r);
                _showBanner('倍速已切换为 ${r}x');
                _closeMenu();
              },
            ),
        ],
      );
    }

    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 14,
            runSpacing: 14,
            children: [
              TvActionButton(
                autofocus: !widget.fillScreen,
                selected: !widget.fillScreen,
                label: '画面比例：原始自适应',
                onPressed: () {
                  widget.onFillScreenChanged(false);
                  _showBanner('画面比例：原始自适应');
                  _closeMenu();
                },
              ),
              TvActionButton(
                autofocus: widget.fillScreen,
                selected: widget.fillScreen,
                label: '画面比例：全屏铺满',
                onPressed: () {
                  widget.onFillScreenChanged(true);
                  _showBanner('画面比例：全屏铺满');
                  _closeMenu();
                },
              ),
            ],
          ),
          if (widget.qualityVariants.isNotEmpty) ...[
            const SizedBox(height: 18),
            const Text(
              '清晰度',
              style: TextStyle(
                color: TvPalette.textSecondary,
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                for (final v in widget.qualityVariants)
                  TvActionButton(
                    compact: true,
                    selected: v.url == widget.currentQualityUrl,
                    label: v.name,
                    onPressed: () {
                      widget.onQualitySelected(v);
                      _showBanner('清晰度已切换：${v.name}');
                      _closeMenu();
                    },
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
