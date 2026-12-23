import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fqapp/models/book_comment.dart';
import 'package:fqapp/models/chapter_ideas.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/reader_menu_settings.dart';
import 'package:fqapp/widgets/reader/reader_ideas_sheet.dart';
import 'package:fqapp/widgets/reader/reader_paged_view.dart';
import 'support/fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDownAll(disposeReaderPortTestConfiguration);
  final surface = find.byKey(const Key('reader-page-surface'));
  final directory = find.byKey(const Key('reader-desktop-chapter-sidebar'));
  final comments = find.byType(ReaderIdeasSheet);
  final dock = find.byKey(const Key('desktop-reader-dock'));
  final leftPin = find.byKey(const Key('desktop-directory-pin'));
  final rightPin = find.byKey(const Key('desktop-comments-pin'));

  Future<void> open(
    WidgetTester tester, {
    bool paged = true,
    bool left = true,
    TargetPlatform platform = TargetPlatform.windows,
  }) async {
    debugDefaultTargetPlatformOverride = platform;
    addTearDown(() async {
      debugDefaultTargetPlatformOverride = null;
      await tester.binding.setSurfaceSize(null);
    });
    await tester.binding.setSurfaceSize(const Size(1540, 820));
    setSingleChapterPrefs({
      'reader_page_mode': paged ? 'paged' : 'scroll',
      'reader_column_mode': 'single',
      ReaderMenuSettings.preferenceKey: '{"desktopDockComments":true}',
      'reader_desktop_sidebar_open': left,
    });
    final body = List.generate(
      80,
      (i) => '<p idx="$i">第 $i 段，清晨的风从窗边吹来。远处的街道传来一阵清脆的铃声。</p>',
    ).join();
    await pumpReaderWidget(
      tester,
      MaterialApp(
        home: ReaderPage(
          bookId: 'panels',
          title: '测试阅读',
          chapters: [Chapter(itemId: 'first', title: '第一章', volumeName: '')],
          startIndex: 0,
          readerStore: MemoryReaderStore(),
          chapterCache: MemoryChapterCache(),
          chapterLoader: (_) async =>
              parseChapterContent('<article>$body</article>').toCacheText(),
          ideasLoader: (_) async => const ChapterIdeas(
            paragraphs: [
              ParagraphIdeas(paraIndex: 1, count: 17),
              ParagraphIdeas(paraIndex: 2, count: 32),
            ],
          ),
          commentResolver: (chapter, paragraph, cursor) async =>
              BookCommentPage(
                comments: [
                  BookComment(
                    id: 'test',
                    text: '测试评论',
                    userName: '读者',
                    userId: 'u',
                    userAvatar: '',
                  ),
                ],
                totalCount: 1,
              ),
        ),
      ),
    );
    await pumpReaderAndSettle(tester);
  }

  Future<void> click(
    WidgetTester tester,
    Finder target, {
    double fraction = .5,
  }) async {
    final rect = tester.getRect(target);
    await tester.tapAt(
      Offset(rect.left + rect.width * fraction, rect.center.dy),
      kind: PointerDeviceKind.mouse,
    );
    await pumpReaderAndSettle(tester);
  }

  ReaderPagedView page(WidgetTester tester) =>
      tester.widget<ReaderPagedView>(find.byType(ReaderPagedView));

  testWidgets('a body click dismisses both panels before the next-page zone', (
    tester,
  ) async {
    await open(tester);
    await click(tester, find.text('17'));
    expect(directory, findsOneWidget);
    expect(comments, findsOneWidget);
    await click(tester, find.text('32'));
    expect(tester.widget<ReaderIdeasSheet>(comments).quote, contains('第 2 段'));
    expect(directory, findsOneWidget);
    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: tester.getCenter(surface),
        scrollDelta: const Offset(0, 120),
      ),
    );
    await pumpReaderAndSettle(tester);
    expect(directory, findsOneWidget);
    expect(comments, findsOneWidget);
    final original = page(tester);
    expect(original.pageIndex, greaterThan(0));
    final anchor = original.layout.pages[original.pageIndex].start;
    await click(tester, surface, fraction: .88);
    expect(directory, findsNothing);
    expect(comments, findsNothing);
    expect(dock, findsNothing);
    final resized = page(tester);
    expect(resized.layout.pages[resized.pageIndex].start, anchor);
    await click(tester, surface, fraction: .88);
    expect(page(tester).pageIndex, resized.pageIndex + 1);
  });

  testWidgets(
    'pins act independently, remember the setting and allow explicit close',
    (tester) async {
      await open(tester, platform: TargetPlatform.linux);
      await click(tester, leftPin);
      expect(find.byTooltip('取消固定目录'), findsOneWidget);
      await click(tester, find.text('17'));
      await click(tester, surface);
      expect(comments, findsNothing);
      expect(directory, findsOneWidget);
      expect(dock, findsNothing);
      await click(tester, find.text('17'));
      await click(tester, rightPin);
      expect(find.byTooltip('取消固定评论'), findsOneWidget);
      await click(tester, surface);
      expect(dock, findsOneWidget);
      expect(directory, findsOneWidget);
      expect(comments, findsOneWidget);
      await click(tester, surface);
      expect(dock, findsNothing);
      await click(tester, leftPin);
      await click(tester, surface);
      expect(directory, findsNothing);
      expect(comments, findsOneWidget);
      expect(dock, findsNothing);
      final settings = await ReaderMenuSettings.load();
      expect(settings.flag('desktopDirectoryPinned'), isFalse);
      expect(settings.flag('desktopCommentsPinned'), isTrue);
      await click(tester, find.byKey(const Key('reader-ideas-close')));
      expect(comments, findsNothing);
      await click(tester, find.text('17'));
      expect(find.byTooltip('取消固定评论'), findsOneWidget);
      await click(tester, rightPin);
      await click(tester, surface);
      expect(comments, findsNothing);
      expect(dock, findsNothing);
      await click(tester, surface);
      expect(dock, findsOneWidget);
    },
  );

  testWidgets(
    'selection and scrolling keep the directory, single click closes it',
    (tester) async {
      await open(tester, paged: false, platform: TargetPlatform.macOS);
      final text = tester.getRect(
        find.byKey(const ValueKey('reader-paragraph-0')),
      );
      await tester.longPressAt(text.topLeft + const Offset(45, 12));
      await pumpReaderAndSettle(tester);
      expect(
        find.byKey(const ValueKey('reader-selection-handle-end')),
        findsOneWidget,
      );
      expect(directory, findsOneWidget);
      await click(tester, surface);
      expect(directory, findsOneWidget);
      await tester.drag(surface, const Offset(0, -300));
      await pumpReaderAndSettle(tester);
      expect(directory, findsOneWidget);
      await click(tester, surface);
      expect(directory, findsNothing);
      expect(dock, findsNothing);
    },
  );

  testWidgets('wide touch readers do not get desktop pins', (tester) async {
    await open(tester, platform: TargetPlatform.android);
    await click(tester, find.text('17'));
    expect(comments, findsOneWidget);
    expect(leftPin, findsNothing);
    expect(rightPin, findsNothing);
  });
}
