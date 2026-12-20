import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/tv_mode.dart';
import 'package:fqapp/tv/tv_focus_widgets.dart';
import 'package:fqapp/tv/tv_player_overlay.dart';
import 'package:fqapp/tv/tv_search_view.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
}
