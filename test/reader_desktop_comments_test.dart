import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fqapp/models/book_comment.dart';
import 'package:fqapp/models/chapter_ideas.dart';
import 'package:fqapp/models/comment_reply.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/reader_menu_settings.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/widgets/comment_images.dart';
import 'package:fqapp/widgets/reader/reader_ideas_panel.dart';
import 'package:fqapp/widgets/reader/reader_ideas_sheet.dart';
import 'package:fqapp/widgets/reader/reader_illustration.dart';
import 'package:fqapp/widgets/reader/reader_paged_view.dart';

import 'support/fakes.dart';

const _ideas = ChapterIdeas(
  paragraphs: [
    ParagraphIdeas(paraIndex: 2, count: 17),
    ParagraphIdeas(paraIndex: 8, count: 32),
  ],
);

void main() {
  tearDownAll(disposeReaderPortTestConfiguration);

  for (final platform in [
    TargetPlatform.windows,
    TargetPlatform.macOS,
    TargetPlatform.linux,
    TargetPlatform.android,
  ]) {
    testWidgets(
      '$platform paragraph comments use the right rail only on wide desktops',
      (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() async {
          debugDefaultTargetPlatformOverride = null;
          await tester.binding.setSurfaceSize(null);
        });
        await tester.binding.setSurfaceSize(const Size(1380, 840));
        setSingleChapterPrefs({
          'reader_page_mode': 'paged',
          ReaderMenuSettings.preferenceKey: '{"desktopDockComments":true}',
        });
        final lookups = <int>[];
        await pumpReaderWidget(
          tester,
          MaterialApp(
            home: ReaderPage(
              bookId: 'desk-comments',
              title: '段评测试',
              chapters: [
                Chapter(itemId: 'chapter', title: '第一章', volumeName: ''),
              ],
              startIndex: 0,
              readerStore: MemoryReaderStore(),
              chapterCache: MemoryChapterCache(),
              chapterLoader: (_) async => parseChapterContent(
                '<article><p idx="2">第一段正文。</p><p idx="8">第二段正文。</p></article>',
              ).toCacheText(),
              ideasLoader: (_) async => _ideas,
              commentResolver: (chapter, paragraph, cursor) async {
                final id = paragraph.paraIndex;
                lookups.add(id);
                return BookCommentPage(
                  comments: [
                    BookComment(
                      id: 'comment-$id',
                      text: '段评$id',
                      userName: '读者',
                      userId: 'u',
                      userAvatar: '',
                    ),
                  ],
                  totalCount: paragraph.count,
                );
              },
            ),
          ),
        );
        await pumpReaderAndSettle(tester);
        Future<void> open(String label) async {
          await tester.tap(find.text(label));
          await pumpReaderAndSettle(tester);
        }

        await open('17');
        final sheet = find.byType(ReaderIdeasSheet);
        final quote = find.byKey(const Key('reader-ideas-quote'));
        expect(sheet, findsOneWidget);
        if (platform == TargetPlatform.android) {
          expect(find.byType(ReaderIdeasPanel), findsOneWidget);
          expect(quote, findsNothing);
          return;
        }
        expect(find.byType(ReaderIdeasPanel), findsNothing);
        expect(tester.getRect(sheet).right, 1380);
        expect(tester.getRect(sheet).left, greaterThanOrEqualTo(540));
        expect(tester.widget<ReaderIdeasSheet>(sheet).quote, '第一段正文。');
        final first = tester
            .widget<ReaderPagedView>(find.byType(ReaderPagedView))
            .selection;
        expect(first, isNotNull);
        await open('32');
        expect(tester.widget<ReaderIdeasSheet>(sheet).quote, '第二段正文。');
        final second = tester
            .widget<ReaderPagedView>(find.byType(ReaderPagedView))
            .selection;
        expect(second!.start, greaterThan(first!.start));
        await tester.tap(quote);
        await pumpReaderAndSettle(tester);
        expect(sheet, findsOneWidget);
        await tester.tap(find.byKey(const Key('reader-ideas-close')));
        await pumpReaderAndSettle(tester);
        expect(sheet, findsNothing);
        expect(find.byType(ReaderPage), findsOneWidget);
        // The location anchor survives repagination as the right rail closes.
        final paged = tester.widget<ReaderPagedView>(
          find.byType(ReaderPagedView),
        );
        expect(paged.pageIndex, paged.layout.pageForOffset(second.start));
        await open('32');
        expect(lookups, [
          2,
          8,
        ], reason: 'Reopening uses the cached first page.');
        await tester.tap(find.byKey(const Key('reader-ideas-close')));
        await tester.binding.setSurfaceSize(const Size(700, 840));
        await pumpReaderAndSettle(tester);
        await open('32');
        expect(find.byType(ReaderIdeasPanel), findsOneWidget);
        expect(quote, findsNothing);
      },
    );
  }

  testWidgets(
    'docked comments keep folded media hidden and lay out reply images in a bounded grid',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      const picture = 'https://example.invalid/desk.jpg';
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ReaderIdeasSheet(
              onDockClose: () {},
              ideas: _ideas,
              preset: ReaderThemePreset.light,
              hideImages: true,
              loadComments: (_, _) async => const BookCommentPage(
                comments: [
                  BookComment(
                    id: 'top',
                    userId: 'u',
                    userName: '读者',
                    userAvatar: '',
                    text: '评论正文',
                    collapsedByServer: true,
                    imageUrls: [picture],
                    replyCount: 1,
                  ),
                ],
                totalCount: 1,
              ),
              pagedReplyLoader: (_, _) async => const CommentReplyPage(
                replies: [
                  CommentReply(
                    id: 'reply',
                    userId: 'v',
                    userName: '回复者',
                    userAvatar: '',
                    text: '回复正文',
                    imageUrls: [
                      picture,
                      picture,
                      picture,
                      picture,
                      picture,
                      picture,
                    ],
                  ),
                ],
                totalCount: 1,
                hasMore: false,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(CommentImages), findsNothing);
      expect(find.text('评论正文'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('reader_ideas_expand_top')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('reader_reply_toggle_top')));
      await tester.pumpAndSettle();
      expect(find.byType(CommentImages), findsNothing);
      expect(
        find.byKey(const ValueKey('reader_reply_hidden_images_reply')),
        findsOneWidget,
      );
      final toggle = find.byKey(const Key('reader-ideas-toggle-media'));
      await tester.tap(toggle);
      await tester.pump();
      final images = find.byType(ReaderIllustration);
      expect(images, findsNWidgets(7));
      expect(
        tester.widget<ReaderIllustration>(images.first).thumbnailFit,
        BoxFit.contain,
      );
      expect(tester.getSize(images.first).height, lessThanOrEqualTo(292));
      final grid = List.generate(6, (i) => tester.getRect(images.at(i + 1)));
      expect(grid[0].width, grid[0].height);
      expect(grid[0].top, grid[2].top);
      expect(grid[3].top, greaterThan(grid[0].bottom));
      expect(grid[3].left, grid[0].left);
      expect(grid[5].right, lessThanOrEqualTo(320));
      await tester.tap(toggle);
      await tester.pump();
      expect(images, findsNothing);
      expect(
        find.byKey(const ValueKey('reader_reply_hidden_images_reply')),
        findsOneWidget,
      );
    },
  );
}
