import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/models/video_fit.dart';
import 'package:fqapp/services/native_player.dart';
import 'package:fqapp/services/tv_mode.dart';
import 'package:fqapp/tv/tv_focus_widgets.dart';
import 'package:fqapp/tv/tv_player_overlay.dart';
import 'package:fqapp/tv/tv_search_view.dart';
import 'package:fqapp/widgets/video_player_chrome.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _TvPortraitPlayer extends NativePlayer {
  @override
  int get videoWidth => 1080;

  @override
  int get videoHeight => 1920;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('TvModeService', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('支持手动切换 TV 模式并持久化', () async {
      final prefs = await SharedPreferences.getInstance();
      await TvModeService.instance.initialize(prefs);
      await TvModeService.instance.setOverride(TvModeOverride.on);
      expect(TvModeService.instance.isTvMode.value, isTrue);

      await TvModeService.instance.setOverride(TvModeOverride.off);
      expect(TvModeService.instance.isTvMode.value, isFalse);

      await TvModeService.instance.setOverride(TvModeOverride.auto);
      expect(TvModeService.instance.override, TvModeOverride.auto);
    });
  });

  group('TvFocusable', () {
    testWidgets('响应遥控器 Select 与 Enter 确认键触发回调', (tester) async {
      var hits = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TvFocusable(
              autofocus: true,
              onActivate: () => hits++,
              builder: (_, focused) => Text(focused ? 'FOCUSED' : 'IDLE'),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('FOCUSED'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pump();
      expect(hits, 1);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(hits, 2);
    });
  });

  group('TvPlayerControlLayer', () {
    final episodes = List.generate(
      5,
      (i) => Chapter(itemId: 'ep_${i + 1}', title: '第${i + 1}集', volumeName: ''),
    );

    testWidgets('响应遥控器上下键切集、菜单键打开倍速选集菜单、返回关闭菜单不退页', (tester) async {
      int? selectedEpisode;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TvPlayerControlLayer(
              player: null,
              title: '测试短剧',
              episodes: episodes,
              currentIndex: 2,
              duration: const Duration(minutes: 2),
              playing: true,
              fillScreen: false,
              qualityVariants: const [],
              currentQualityUrl: null,
              onSelectEpisode: (i) => selectedEpisode = i,
              onPlaybackRateChanged: (_) async {},
              onQualitySelected: (_) {},
              onFillScreenChanged: (_) {},
              child: const SizedBox.expand(),
            ),
          ),
        ),
      );
      await tester.pump();

      // 按上键切上一集 (2 -> 1)
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(selectedEpisode, 1);

      // 按下键切下一集 (2 -> 3)
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(selectedEpisode, 3);

      // 按菜单键打开选集与倍速遥控菜单
      await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu);
      await tester.pumpAndSettle();
      expect(find.text('选集 (5)'), findsOneWidget);
      expect(find.text('画面与清晰度'), findsOneWidget);

      // 按 Escape 关闭菜单
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('画面与清晰度'), findsNothing);

      // 长按 OK (Select >= 450ms) 呼出选集菜单（兼容无菜单键的极简电视遥控器）
      await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(find.text('选集 (5)'), findsOneWidget);
    });
  });

  group('TvSearchView', () {
    testWidgets('搜索框为空时按左键可将焦点退回左侧导航栏', (tester) async {
      SharedPreferences.setMockInitialValues({});
      var returnedLeft = false;
      final entryFocus = FocusNode();
      addTearDown(entryFocus.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TvSearchView(
              onOpenItem: (_) {},
              entryFocusNode: entryFocus,
              onRequestLeftRail: () => returnedLeft = true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      entryFocus.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      expect(returnedLeft, isTrue);
    });
  });

  group('TvFocusable cross-tab scope entry', () {
    testWidgets('反复切换 Tab 后通过 scope 遍历仍可多次进入右侧海报', (tester) async {
      final scope = FocusScopeNode(debugLabel: 'test-content-scope');
      final rail0 = FocusNode(debugLabel: 'rail-0');
      final rail1 = FocusNode(debugLabel: 'rail-1');
      addTearDown(() {
        scope.dispose();
        rail0.dispose();
        rail1.dispose();
      });

      var tab = 0;
      void enterRight() {
        final candidates = scope.traversalDescendants
            .where((n) => n.canRequestFocus && n.context != null)
            .toList();
        final preferred = candidates.cast<FocusNode?>().firstWhere(
          (n) => n?.debugLabel == 'tv-poster-card',
          orElse: () => null,
        );
        (preferred ?? candidates.first).requestFocus();
      }

      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, setState) => Scaffold(
              body: Row(
                children: [
                  Column(
                    children: [
                      TvActionButton(
                        focusNode: rail0,
                        autofocus: true,
                        label: '短剧',
                        onFocusChange: (f) {
                          if (f) setState(() => tab = 0);
                        },
                        onKeyEvent: (_, e) {
                          if (e is KeyDownEvent &&
                              e.logicalKey == LogicalKeyboardKey.arrowRight) {
                            enterRight();
                            return KeyEventResult.handled;
                          }
                          return KeyEventResult.ignored;
                        },
                        onPressed: enterRight,
                      ),
                      TvActionButton(
                        focusNode: rail1,
                        label: '漫剧',
                        onFocusChange: (f) {
                          if (f) setState(() => tab = 1);
                        },
                        onKeyEvent: (_, e) {
                          if (e is KeyDownEvent &&
                              e.logicalKey == LogicalKeyboardKey.arrowRight) {
                            enterRight();
                            return KeyEventResult.handled;
                          }
                          return KeyEventResult.ignored;
                        },
                        onPressed: enterRight,
                      ),
                    ],
                  ),
                  Expanded(
                    child: FocusScope(
                      node: scope,
                      child: SizedBox(
                        width: 220,
                        height: 320,
                        child: TvPosterCard(
                          key: ValueKey('poster-$tab'),
                          title: tab == 0 ? '短剧A' : '漫剧B',
                          coverUrl: '',
                          onKeyEvent: (_, e) {
                            if (e is KeyDownEvent &&
                                e.logicalKey == LogicalKeyboardKey.arrowLeft) {
                              (tab == 0 ? rail0 : rail1).requestFocus();
                              return KeyEventResult.handled;
                            }
                            return KeyEventResult.ignored;
                          },
                          onTap: () {},
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 第 1 轮：短剧 -> 右侧海报 -> 左回导航栏
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-poster-card');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      expect(rail0.hasFocus, isTrue);

      // 第 2 轮：下切漫剧 -> 右侧海报 -> 左回导航栏
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(rail1.hasFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-poster-card');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      expect(rail1.hasFocus, isTrue);

      // 第 3 轮：上切回短剧 -> 再次进入右侧海报
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(rail0.hasFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-poster-card');
    });
  });

  group('VideoPlayerChrome TV aspect ratio', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      await TvModeService.instance.initialize(prefs);
      await TvModeService.instance.setOverride(TvModeOverride.on);
    });

    tearDown(() async {
      await TvModeService.instance.setOverride(TvModeOverride.off);
    });

    testWidgets('TV 模式下竖屏视频默认保持 9:16 原始比例居中，不被拉伸为 16:9', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final player = _TvPortraitPlayer();
      await tester.pumpWidget(
        MaterialApp(
          home: VideoPlayerChrome(
            player: player,
            title: '测试竖屏短剧',
            episodes: [
              Chapter(itemId: 'ep1', title: '第1集', volumeName: ''),
            ],
            currentIndex: 0,
            playingIndex: 0,
            duration: const Duration(minutes: 2),
            playing: true,
            shortSeries: true,
            videoFit: VideoFit.contain,
            onSelectEpisode: (_) async {},
            onError: (_) {},
            child: const ColoredBox(color: Colors.blue),
          ),
        ),
      );
      await tester.pump();

      final frameRect = tester.getRect(find.byKey(const ValueKey('video-frame')));
      expect(frameRect.height, closeTo(1080.0, 0.5));
      expect(frameRect.width, closeTo(607.5, 0.5));
      expect(frameRect.center.dx, closeTo(960.0, 0.5));
    });
  });
}
